import Foundation
import ToolboxCore

/// 真实 Colab CLI 后端：所有外部命令统一通过 ToolboxCore.ProcessHost 执行。
public actor RealColabBackend: ColabBackend {
    private let processHost: ProcessHost
    private let settingsStore: ColabSettingsStore
    private let metadataURL: URL
    private let skipKeychainPrecheck: Bool
    private var managedRecords: [String: ManagedSessionRecord]
    private var lastKnownUsage: (balance: Double, rate: Double?, updatedAt: Date)?

    public init(
        processHost: ProcessHost,
        settingsStore: ColabSettingsStore,
        metadataDirectory: URL? = nil,
        skipKeychainPrecheck: Bool = false
    ) {
        self.processHost = processHost
        self.settingsStore = settingsStore
        self.skipKeychainPrecheck = skipKeychainPrecheck

        let baseDir: URL
        if let metadataDirectory {
            baseDir = metadataDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.metadataURL = baseDir.appendingPathComponent("colab-managed-sessions.json", isDirectory: false)
        self.managedRecords = Self.loadMetadata(from: self.metadataURL)
    }

    private func resolveCLIPath() -> String? {
        let custom = settingsStore.load().customCLIPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return ProcessHost.resolveExecutable(custom)
        }
        let home = NSHomeDirectory()
        let extras = [
            "\(home)/.local/bin/colab",
            "\(home)/.uv/tools/google-colab-cli/bin/colab",
            "/opt/homebrew/bin/colab",
            "/usr/local/bin/colab"
        ]
        return ProcessHost.resolveExecutable("colab", extraCandidates: extras)
    }

    /// 零副作用检查本地是否存在 google-colab-cli OAuth 凭据（绝不读取或暴露凭据内容）。
    /// 避免未登录时直接跑 `colab whoami` 触发交互式授权流并报 EOFError。
    public func hasLocalOAuthCredential() async -> Bool {
        if skipKeychainPrecheck {
            return true
        }
        let legacyToken = NSString(string: "~/.config/colab-cli/token.json").expandingTildeInPath
        if FileManager.default.fileExists(atPath: legacyToken) {
            return true
        }
        if let out = try? await processHost.run(
            executable: "/usr/bin/security",
            arguments: ["find-generic-password", "-s", "google-colab-cli", "-a", "oauth_token"],
            timeout: .seconds(5)
        ), out.isSuccess {
            return true
        }
        return false
    }

    public func checkEnvironment() async -> EnvironmentReport {
        let now = Date()
        guard let cliPath = resolveCLIPath() else {
            return EnvironmentReport(cliPath: nil, cliVersion: nil, state: .cliMissing, checkedAt: now)
        }

        // 官方 google-colab-cli 使用 `colab version`（输出 "Version: 0.8.1"），兼容回退 `--version`
        var versionString: String?
        if let verOut = try? await processHost.run(executable: cliPath, arguments: ["version"], timeout: .seconds(10)),
           verOut.isSuccess {
            let text = (verOut.stdout.isEmpty ? verOut.stderr : verOut.stdout)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            versionString = text.components(separatedBy: .newlines).first
        } else if let verOut = try? await processHost.run(executable: cliPath, arguments: ["--version"], timeout: .seconds(10)),
                  verOut.isSuccess {
            let text = (verOut.stdout.isEmpty ? verOut.stderr : verOut.stdout)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            versionString = text.components(separatedBy: .newlines).first
        }

        if !(await hasLocalOAuthCredential()) {
            return EnvironmentReport(
                cliPath: cliPath,
                cliVersion: versionString,
                state: .notSignedIn(details: "请在终端运行 `colab whoami` 按提示完成 Google 授权"),
                checkedAt: now
            )
        }

        do {
            let whoami = try await processHost.run(executable: cliPath, arguments: ["whoami"], timeout: .seconds(15))
            if whoami.isSuccess {
                let email = ColabCLIParser.parseAccountEmail(from: whoami.stdout + "\n" + whoami.stderr)
                return EnvironmentReport(
                    cliPath: cliPath,
                    cliVersion: versionString,
                    state: .ready(accountEmail: email),
                    checkedAt: now
                )
            } else {
                let combined = (whoami.stderr + "\n" + whoami.stdout)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = combined.lowercased()
                if lower.contains("authorize") || lower.contains("eof") || lower.contains("login")
                    || lower.contains("auth") || lower.contains("credential") || lower.contains("token") {
                    return EnvironmentReport(
                        cliPath: cliPath,
                        cliVersion: versionString,
                        state: .notSignedIn(details: "登录凭据已失效或未授权，请在终端运行 `colab whoami` 重新登录"),
                        checkedAt: now
                    )
                }
                return EnvironmentReport(
                    cliPath: cliPath,
                    cliVersion: versionString,
                    state: .error(combined.isEmpty ? "colab whoami 返回退出码 \(whoami.exitCode)" : combined),
                    checkedAt: now
                )
            }
        } catch {
            return EnvironmentReport(
                cliPath: cliPath,
                cliVersion: versionString,
                state: .error(error.localizedDescription),
                checkedAt: now
            )
        }
    }

    public func fetchSessions() async throws -> [ColabRuntime] {
        guard let cliPath = resolveCLIPath() else {
            throw ColabBackendError.cliNotFound
        }

        let output = try await processHost.run(executable: cliPath, arguments: ["sessions"], timeout: .seconds(20))
        guard output.isSuccess else {
            throw ColabBackendError.commandFailed(command: "colab sessions", exitCode: output.exitCode, stderr: output.stderr)
        }

        let runtimes = ColabCLIParser.parseSessions(from: output.stdout, managedMetadata: managedRecords)

        // 清理远端已停止的旧托管记录，防止元数据文件无限增长
        let activeNames = Set(runtimes.map(\.name))
        let staleKeys = managedRecords.keys.filter { !activeNames.contains($0) }
        if !staleKeys.isEmpty {
            for key in staleKeys { managedRecords.removeValue(forKey: key) }
            persistMetadata()
        }

        return runtimes
    }

    public func fetchUsage() async -> UsageSnapshot {
        guard let cliPath = resolveCLIPath() else {
            return staleOrUnknown(reason: "未检测到 colab CLI")
        }

        do {
            let output = try await processHost.run(executable: cliPath, arguments: ["usage"], timeout: .seconds(20))
            guard output.isSuccess else {
                let msg = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return staleOrUnknown(reason: msg.isEmpty ? "colab usage 失败（退出码 \(output.exitCode)）" : msg)
            }

            let parsed = ColabCLIParser.parseUsage(from: output.stdout)
            if case .known(let balance, let rate, let updatedAt) = parsed {
                lastKnownUsage = (balance, rate, updatedAt)
                return parsed
            }
            if case .unknown(let reason) = parsed {
                return staleOrUnknown(reason: reason)
            }
            return parsed
        } catch {
            return staleOrUnknown(reason: error.localizedDescription)
        }
    }

    public func startSession(_ request: StartSessionRequest) async throws -> ColabRuntime {
        guard ColabCLIParser.isValidSessionName(request.name) else {
            throw ColabBackendError.invalidSessionName(request.name)
        }
        guard let cliPath = resolveCLIPath() else {
            throw ColabBackendError.cliNotFound
        }

        var args = ["new", "-s", request.name]
        args.append(contentsOf: request.accelerator.cliFlags)
        if request.highRAM {
            args.append("--high-mem")
        }

        let output = try await processHost.run(executable: cliPath, arguments: args, timeout: .seconds(90))
        guard output.isSuccess else {
            throw ColabBackendError.commandFailed(
                command: "colab \(args.joined(separator: " "))",
                exitCode: output.exitCode,
                stderr: output.stderr.isEmpty ? output.stdout : output.stderr
            )
        }

        let now = Date()
        let autoStopAt: Date? = request.autoStopMinutes > 0
            ? now.addingTimeInterval(TimeInterval(request.autoStopMinutes * 60))
            : nil

        var watchdogStarted = false
        if request.autoStopMinutes > 0 {
            watchdogStarted = await installRemoteWatchdog(
                cliPath: cliPath,
                sessionName: request.name,
                afterSeconds: request.autoStopMinutes * 60
            )
        }

        let record = ManagedSessionRecord(
            name: request.name,
            accelerator: request.accelerator,
            highRAM: request.highRAM,
            startedAt: now,
            autoStopAt: autoStopAt,
            watchdogActive: watchdogStarted
        )
        managedRecords[request.name] = record
        persistMetadata()

        return ColabRuntime(
            id: request.name,
            name: request.name,
            accelerator: request.accelerator,
            highRAM: request.highRAM,
            region: nil,
            startedAt: now,
            autoStopAt: autoStopAt,
            estimatedBurnRatePerHour: request.accelerator.referenceBurnRatePerHour,
            estimatedSpent: 0,
            managedByApp: true,
            watchdogActive: watchdogStarted
        )
    }

    public func stopSession(name: String) async throws {
        guard let cliPath = resolveCLIPath() else {
            throw ColabBackendError.cliNotFound
        }

        let output = try await processHost.run(
            executable: cliPath,
            arguments: ["stop", "-s", name],
            timeout: .seconds(30)
        )
        guard output.isSuccess else {
            throw ColabBackendError.commandFailed(command: "colab stop -s \(name)", exitCode: output.exitCode, stderr: output.stderr)
        }

        managedRecords.removeValue(forKey: name)
        persistMetadata()
    }

    public func extendAutoStop(sessionName: String, additionalMinutes: Int) async throws -> Date {
        guard let cliPath = resolveCLIPath() else {
            throw ColabBackendError.cliNotFound
        }
        guard var record = managedRecords[sessionName] else {
            throw ColabBackendError.externalSessionCannotExtend
        }

        let base = max(Date(), record.autoStopAt ?? Date())
        let newTarget = base.addingTimeInterval(TimeInterval(additionalMinutes * 60))
        let remainingSeconds = max(60, Int(newTarget.timeIntervalSinceNow))

        let watchdogOK = await installRemoteWatchdog(
            cliPath: cliPath,
            sessionName: sessionName,
            afterSeconds: remainingSeconds
        )
        record.autoStopAt = newTarget
        record.watchdogActive = watchdogOK
        managedRecords[sessionName] = record
        persistMetadata()
        return newTarget
    }

    public func fetchSessionURL(name: String) async throws -> URL {
        guard let cliPath = resolveCLIPath() else {
            throw ColabBackendError.cliNotFound
        }
        let output = try await processHost.run(
            executable: cliPath,
            arguments: ["url", "-s", name],
            timeout: .seconds(15)
        )
        guard output.isSuccess else {
            throw ColabBackendError.commandFailed(
                command: "colab url -s \(name)",
                exitCode: output.exitCode,
                stderr: output.stderr.isEmpty ? output.stdout : output.stderr
            )
        }
        let rawLine = output.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") })

        guard let rawLine, let url = URL(string: rawLine) else {
            throw ColabBackendError.commandFailed(
                command: "colab url -s \(name)",
                exitCode: 1,
                stderr: "未解析到有效的 Colab 浏览器链接：\(output.stdout)"
            )
        }
        return url
    }

    /// 在远端 Colab Runtime 中启动轻量后台定时退出进程，确保本地 Mac 关机或应用关闭后也能自动停机。
    private func installRemoteWatchdog(cliPath: String, sessionName: String, afterSeconds: Int) async -> Bool {
        let safeSeconds = max(60, afterSeconds)
        // 通过 PID 文件支持多次延长（先杀旧 watchdog，再起新 watchdog）
        let remoteCmd = """
        if [ -f /tmp/mactoolbox_watchdog.pid ]; then kill $(cat /tmp/mactoolbox_watchdog.pid) 2>/dev/null || true; fi; \
        nohup sh -c 'sleep \(safeSeconds) && kill -9 1' >/dev/null 2>&1 & echo $! > /tmp/mactoolbox_watchdog.pid
        """
        do {
            let result = try await processHost.run(
                executable: cliPath,
                arguments: ["ssh", "-s", sessionName, "--", "sh", "-c", remoteCmd],
                timeout: .seconds(25)
            )
            return result.isSuccess
        } catch {
            AppLogger.colab.warning("Failed to arm remote watchdog for \(sessionName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func staleOrUnknown(reason: String) -> UsageSnapshot {
        if let last = lastKnownUsage {
            return .stale(
                balance: last.balance,
                burnRatePerHour: last.rate,
                updatedAt: last.updatedAt,
                reason: reason
            )
        }
        return .unknown(reason: reason)
    }

    private func persistMetadata() {
        do {
            try FileManager.default.createDirectory(
                at: metadataURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(managedRecords)
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            AppLogger.colab.error("Failed to persist managed session records: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func loadMetadata(from url: URL) -> [String: ManagedSessionRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([String: ManagedSessionRecord].self, from: data) else {
            return [:]
        }
        return records
    }
}
