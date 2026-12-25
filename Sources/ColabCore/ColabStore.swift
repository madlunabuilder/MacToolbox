import AppKit
import Foundation
import Observation
import ToolboxCore

/// Colab 核心响应式状态容器（@MainActor + @Observable 细粒度追踪）。
/// 性能特性：
/// - 仅在存在活跃 Runtime 时运行低频后台守护轮询；无会话时自动停止轮询，CPU 占用 ≈ 0%。
/// - 不运行每秒定时刷新的 Timer（倒计时由 SwiftUI 原生 Text(..., style: .timer) 驱动）。
@MainActor
@Observable
public final class ColabStore {
    public private(set) var settings: ColabSettings
    public private(set) var environment: EnvironmentReport = EnvironmentReport()
    public private(set) var sessions: [ColabRuntime] = []
    public var selectedSessionName: String?
    public private(set) var scripts: [ColabScript] = []
    public private(set) var history: [ColabSessionHistoryEntry] = []
    public private(set) var usage: UsageSnapshot = .unknown(reason: "尚未刷新")
    public private(set) var guardStatus: CostGuardStatus = .idle

    public private(set) var isRefreshing: Bool = false
    public private(set) var isMutating: Bool = false
    public private(set) var isAwaitingLogin: Bool = false
    public private(set) var lastRefreshedAt: Date?
    public private(set) var lastError: String?
    public private(set) var isPollingActive: Bool = false

    private let settingsStore: ColabSettingsStore
    private let scriptStore: ColabScriptStore
    private let historyStore: ColabHistoryStore
    private let backend: any ColabBackend
    private let notifications: NotificationService
    private let terminal: TerminalLauncher

    private var pollingTask: Task<Void, Never>?
    private var loginWatchTask: Task<Void, Never>?
    private var lastAlertFingerprint: String?
    private var started = false

    public init(
        processHost: ProcessHost,
        notifications: NotificationService,
        terminal: TerminalLauncher,
        settingsStore: ColabSettingsStore = ColabSettingsStore(),
        scriptStore: ColabScriptStore = ColabScriptStore(),
        historyStore: ColabHistoryStore = ColabHistoryStore(),
        backend: (any ColabBackend)? = nil
    ) {
        self.settingsStore = settingsStore
        self.scriptStore = scriptStore
        self.historyStore = historyStore
        let loaded = settingsStore.load()
        self.settings = loaded
        self.scripts = scriptStore.load()
        self.history = historyStore.load()
        self.backend = backend ?? RealColabBackend(processHost: processHost, settingsStore: settingsStore)
        self.notifications = notifications
        self.terminal = terminal
    }

    public var selectedSession: ColabRuntime? {
        if let selectedSessionName,
           let matched = sessions.first(where: { $0.name == selectedSessionName }) {
            return matched
        }
        return sessions.first
    }

    public var totalEstimatedBurnRate: Double {
        if let reported = usage.burnRatePerHour, reported > 0 {
            return reported
        }
        return sessions.reduce(0.0) { $0 + $1.estimatedBurnRatePerHour }
    }

    public var estimatedRemainingHours: Double? {
        usage.estimatedRemainingHours(fallbackBurnRate: totalEstimatedBurnRate)
    }

    public var hasExternalSessions: Bool {
        sessions.contains(where: { !$0.managedByApp })
    }

    // MARK: - Lifecycle

    public func start() {
        guard !started else { return }
        started = true
        Task { [weak self] in
            await self?.refreshAll(checkEnv: true)
        }
    }

    public func stop() {
        started = false
        stopPolling()
        cancelLogin()
    }

    // MARK: - Terminal Login Flow

    public func beginLogin() {
        let cli = environment.cliPath ?? "colab"
        do {
            try terminal.open(
                executable: cli,
                arguments: ["whoami"],
                title: "MacToolbox · 登录 Google Colab（按提示在浏览器授权后，把授权码粘贴到这里）",
                scriptName: "colab-login"
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            return
        }

        loginWatchTask?.cancel()
        isAwaitingLogin = true

        loginWatchTask = Task { [weak self] in
            defer {
                if let self {
                    self.isAwaitingLogin = false
                    self.loginWatchTask = nil
                }
            }

            let deadline = ContinuousClock.now.advanced(by: .seconds(600))
            while !Task.isCancelled && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { break }

                if await self.backend.hasLocalOAuthCredential() {
                    await self.refreshAll(checkEnv: true)
                    break
                }
            }
        }
    }

    public func cancelLogin() {
        loginWatchTask?.cancel()
        loginWatchTask = nil
        isAwaitingLogin = false
    }

    // MARK: - Session Entry (Browser & SSH) & Remote Scripts

    public func selectSession(_ name: String) {
        if sessions.contains(where: { $0.name == name }) {
            selectedSessionName = name
        }
    }

    /// 在默认浏览器中打开连接到该会话的 Colab Notebook。
    public func openInBrowser(sessionName: String) async {
        do {
            let url = try await backend.fetchSessionURL(name: sessionName)
            NSWorkspace.shared.open(url)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 通过 Terminal.app 打开 SSH 连接到该会话。
    public func openSSHTerminal(sessionName: String) {
        let cli = environment.cliPath ?? "colab"
        do {
            try terminal.open(
                executable: cli,
                arguments: ["ssh", "-s", sessionName],
                title: "MacToolbox · SSH 连接到会话 \(sessionName)",
                scriptName: "colab-ssh-\(Self.safeFileToken(sessionName))"
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 在指定会话上运行一条脚本（自动在 macOS 终端弹出并实时流式打印远端日志）。
    public func runScript(
        _ script: ColabScript,
        on sessionName: String,
        inputPath: String? = nil,
        outputPath: String? = nil
    ) {
        let cli = environment.cliPath ?? "colab"
        let rendered = script.renderedCommand(
            sessionName: sessionName,
            inputPath: inputPath,
            outputPath: outputPath
        )
        let safeID = Self.safeFileToken(script.id)

        do {
            switch script.kind {
            case .cliSubcommand:
                let args = rendered
                    .split(whereSeparator: { $0.isWhitespace })
                    .map(String.init)
                try terminal.open(
                    executable: cli,
                    arguments: args,
                    title: "MacToolbox · [\(sessionName)] \(script.name)",
                    scriptName: "colab-script-\(safeID)"
                )
            case .remoteShell:
                let pyWrapper = ColabScript.makeRemoteExecPythonWrapper(shellScript: rendered)
                let payloadURL = try terminal.writePayloadFile(
                    named: "payload-\(safeID).py",
                    contents: pyWrapper
                )
                try terminal.open(
                    executable: cli,
                    arguments: ["exec", "-s", sessionName, "-f", payloadURL.path],
                    title: "MacToolbox · [\(sessionName)] \(script.name)",
                    scriptName: "colab-script-\(safeID)"
                )
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 更新内置/自定义脚本的默认输入输出路径，方便下次直接一键运行。
    public func updateScriptPaths(id: String, inputPath: String?, outputPath: String?) {
        guard let idx = scripts.firstIndex(where: { $0.id == id }) else { return }
        if let inputPath {
            scripts[idx].defaultInputPath = inputPath
        }
        if let outputPath {
            scripts[idx].defaultOutputPath = outputPath
        }
        scriptStore.save(scripts)
    }

    /// 批量更新同一场景下所有带路径脚本的共享输入/输出路径（一次填写，全流程联动）。
    public func updateCategoryPaths(category: String, inputPath: String, outputPath: String) {
        var changed = false
        for idx in scripts.indices where !scripts[idx].isPinned && scripts[idx].category == category && scripts[idx].acceptsPaths {
            scripts[idx].defaultInputPath = inputPath
            scripts[idx].defaultOutputPath = outputPath
            changed = true
        }
        if changed {
            scriptStore.save(scripts)
        }
    }

    public var pinnedScripts: [ColabScript] {
        scripts.filter(\.isPinned)
    }

    /// 所有非置顶工作流脚本的有序分类名列表（如 ["PDF 转换 · MinerU", "语音克隆"]）。
    public var workflowCategories: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for script in scripts where !script.isPinned {
            let cat = script.category.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = cat.isEmpty ? "自定义" : cat
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    public func workflowScripts(in category: String) -> [ColabScript] {
        scripts.filter { !$0.isPinned && $0.category == category }
    }

    public func addCustomScript(
        name: String,
        summary: String,
        category: String,
        command: String,
        defaultInputPath: String? = nil,
        defaultOutputPath: String? = nil,
        tintName: String = "blue"
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedCmd.isEmpty else { return }

        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanIn = defaultInputPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOut = defaultOutputPath?.trimmingCharacters(in: .whitespacesAndNewlines)

        let script = ColabScript(
            name: trimmedName,
            summary: trimmedSummary.isEmpty ? "自定义远端 Shell 脚本" : trimmedSummary,
            icon: "terminal.fill",
            tintName: tintName,
            kind: .remoteShell,
            command: trimmedCmd,
            category: trimmedCategory.isEmpty ? "自定义" : trimmedCategory,
            isPinned: false,
            defaultInputPath: (cleanIn?.isEmpty == false) ? cleanIn : nil,
            defaultOutputPath: (cleanOut?.isEmpty == false) ? cleanOut : nil,
            isBuiltIn: false
        )
        scripts.append(script)
        scriptStore.save(scripts)
    }

    public func deleteCustomScript(id: String) {
        scripts.removeAll { $0.id == id && !$0.isBuiltIn }
        scriptStore.save(scripts)
    }

    // MARK: - Usage History

    public func syncHistoryFromCLI() {
        history = historyStore.syncFromCLILogs()
    }

    public func deleteHistoryEntry(id: String) {
        history = historyStore.delete(id: id)
    }

    public func clearHistory() {
        history = historyStore.clearAll()
    }

    private func archiveEndedSession(_ runtime: ColabRuntime, reason: String) {
        let now = Date()
        let durationHours = max(0, now.timeIntervalSince(runtime.startedAt) / 3600.0)
        let spent = max(runtime.estimatedSpent, durationHours * runtime.estimatedBurnRatePerHour)
        let entry = ColabSessionHistoryEntry(
            id: ColabSessionHistoryEntry.stableID(sessionName: runtime.name, startedAt: runtime.startedAt),
            sessionName: runtime.name,
            accelerator: runtime.accelerator,
            highRAM: runtime.highRAM,
            region: runtime.region,
            startedAt: runtime.startedAt,
            endedAt: now,
            estimatedSpentCU: spent,
            endReason: reason,
            source: .app
        )
        history = historyStore.record(entry)
    }

    private static func safeFileToken(_ raw: String) -> String {
        let allowed = raw.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")) ? ch : "_"
        }
        let result = String(allowed)
        return result.isEmpty ? "task" : String(result.prefix(40))
    }

    // MARK: - Refresh & Adaptive Polling

    public func refreshAll(checkEnv: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        if checkEnv || environment.state == .unknown {
            environment = await backend.checkEnvironment()
        }

        if !environment.state.isReady {
            sessions = []
            selectedSessionName = nil
            usage = .unknown(reason: "尚未登录或 CLI 未就绪")
            guardStatus = .idle
            lastRefreshedAt = Date()
            reconcilePollingLoop()
            return
        }

        do {
            async let fetchedSessions = backend.fetchSessions()
            async let fetchedUsage = backend.fetchUsage()

            let (newSessions, newUsage) = (try await fetchedSessions, await fetchedUsage)
            let previousSessions = sessions
            let activeNames = Set(newSessions.map(\.name))
            for vanished in previousSessions where !activeNames.contains(vanished.name) {
                archiveEndedSession(vanished, reason: "已结束")
            }
            sessions = newSessions
            history = historyStore.syncFromCLILogs()
            syncSelectedSession()
            usage = newUsage
            lastError = nil
            lastRefreshedAt = Date()
            await evaluateGuardAndAct()
        } catch {
            lastError = error.localizedDescription
            usage = await backend.fetchUsage()
            await evaluateGuardAndAct()
        }

        reconcilePollingLoop()
    }

    private func syncSelectedSession() {
        if let current = selectedSessionName,
           sessions.contains(where: { $0.name == current }) {
            return
        }
        selectedSessionName = sessions.first?.name
    }

    private func reconcilePollingLoop() {
        // 性能优化核心：只有存在活跃会话且模块已启动时才开启轮询；空闲时彻底休眠。
        guard started, !sessions.isEmpty else {
            stopPolling()
            return
        }
        guard pollingTask == nil else { return }

        isPollingActive = true
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.settings.guardPolicy.activePollIntervalSeconds ?? 45
                try? await Task.sleep(for: .seconds(max(15, interval)))
                guard !Task.isCancelled, let self else { break }
                await self.refreshAll(checkEnv: false)
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        isPollingActive = false
    }

    // MARK: - Cost Guard

    private func evaluateGuardAndAct() async {
        let status = CostGuardEngine.evaluate(
            sessions: sessions,
            usage: usage,
            policy: settings.guardPolicy
        )
        guardStatus = status

        switch status {
        case .triggered(let reason, let shouldAutoStop):
            await postDedupedAlert(title: "MacToolbox 费用守护触发", body: reason, key: "triggered:\(reason)")
            if shouldAutoStop {
                let managedNames = sessions.filter(\.managedByApp).map(\.name)
                if !managedNames.isEmpty {
                    await stopManagedSessionsForGuard(names: managedNames, reason: reason)
                }
            }
        case .warning(let reason):
            await postDedupedAlert(title: "Colab 计费提醒", body: reason, key: "warning:\(reason)")
        case .cannotVerify(let reason):
            await postDedupedAlert(title: "费用守护无法校验", body: reason, key: "unknown:\(reason)")
        case .idle, .healthy:
            lastAlertFingerprint = nil
        }
    }

    private func stopManagedSessionsForGuard(names: [String], reason: String) async {
        var stopped: [String] = []
        for name in names {
            let target = sessions.first(where: { $0.name == name })
            do {
                try await backend.stopSession(name: name)
                stopped.append(name)
                if let target {
                    archiveEndedSession(target, reason: "费用守护自动停止")
                }
            } catch {
                AppLogger.guardEngine.error("Guard failed to stop \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        if !stopped.isEmpty {
            await notifications.post(
                title: "已自动停止 Colab 会话",
                body: "触发原因：\(reason)。已停止：\(stopped.joined(separator: ", "))"
            )
            if let fresh = try? await backend.fetchSessions() {
                sessions = fresh
                syncSelectedSession()
                reconcilePollingLoop()
            }
        }
    }

    private func postDedupedAlert(title: String, body: String, key: String) async {
        guard lastAlertFingerprint != key else { return }
        lastAlertFingerprint = key
        await notifications.post(title: title, body: body)
    }

    // MARK: - User Actions

    public func startSession(_ request: StartSessionRequest) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        defer { isMutating = false }

        do {
            let created = try await backend.startSession(request)
            selectedSessionName = created.name
            lastError = nil
            await refreshAll(checkEnv: false)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func stopSession(name: String) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        defer { isMutating = false }

        let stoppingRuntime = sessions.first(where: { $0.name == name })
        do {
            try await backend.stopSession(name: name)
            if let stoppingRuntime {
                archiveEndedSession(stoppingRuntime, reason: "手动停止")
            }
            lastError = nil
            await refreshAll(checkEnv: false)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func extendAutoStop(sessionName: String, additionalMinutes: Int = 120) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        defer { isMutating = false }

        do {
            _ = try await backend.extendAutoStop(sessionName: sessionName, additionalMinutes: additionalMinutes)
            lastError = nil
            await refreshAll(checkEnv: false)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: - Settings Mutations

    public func updateSettings(_ transform: (inout ColabSettings) -> Void) {
        let oldPoll = settings.guardPolicy.activePollIntervalSeconds
        let oldCLIPath = settings.customCLIPath

        transform(&settings)
        settings.guardPolicy.activePollIntervalSeconds = max(15, min(600, settings.guardPolicy.activePollIntervalSeconds))
        settingsStore.save(settings)

        if oldPoll != settings.guardPolicy.activePollIntervalSeconds, pollingTask != nil {
            stopPolling()
            reconcilePollingLoop()
        }

        if oldCLIPath != settings.customCLIPath {
            Task { [weak self] in
                await self?.refreshAll(checkEnv: true)
            }
        } else {
            Task { [weak self] in
                await self?.evaluateGuardAndAct()
            }
        }
    }

    public func clearError() {
        lastError = nil
    }
}
