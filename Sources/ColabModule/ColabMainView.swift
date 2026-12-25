import AppKit
import Observation
import SwiftUI
import ColabCore
import ToolboxCore

private enum ColabMainTab: String, CaseIterable, Identifiable {
    case sessions = "会话"
    case workbench = "脚本工作台"
    case settings = "守护与配置"

    var id: String { rawValue }
}

@MainActor
@Observable
private final class ColabMainUIState: ObservableObject {
    var activeTab: ColabMainTab = .sessions
    var showNewSessionSheet: Bool = false
    var pendingStopName: String?
    var showAllHistory: Bool = false
    var confirmClearHistory: Bool = false

    var customCLIPathDraft: String = ""
    var balanceFloorEnabled: Bool = true
    var balanceFloorText: String = "10.0"
    var spendCapEnabled: Bool = true
    var spendCapText: String = "25.0"
    var guardSavedHint: Bool = false
}

/// 主窗口内的 Colab 管理视图：三标签清晰分层（会话 / 脚本工作台 / 守护与配置）+ 右上角随手新建会话。
public struct ColabMainView: View {
    @Bindable var store: ColabStore
    @Bindable var minerUAutomation: MinerUAutomationController
    @StateObject private var ui = ColabMainUIState()

    public init(store: ColabStore, minerUAutomation: MinerUAutomationController) {
        self.store = store
        self.minerUAutomation = minerUAutomation
    }

    public var body: some View {
        @Bindable var ui = ui
        Group {
            switch ui.activeTab {
            case .sessions:
                sessionsOverviewTab(ui: ui)
            case .workbench:
                ColabWorkbenchView(store: store, minerUAutomation: minerUAutomation) {
                    ui.showNewSessionSheet = true
                }
            case .settings:
                guardAndSettingsTab(ui: ui)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $ui.activeTab) {
                    ForEach(ColabMainTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    ui.showNewSessionSheet = true
                } label: {
                    Label("新建会话", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!store.environment.state.isReady || store.isMutating)
                .help("新建 Colab Runtime 会话")

                Button {
                    Task { await store.refreshAll(checkEnv: true) }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)
                .help("刷新余额与会话状态")
            }
        }
        .onAppear {
            syncDraftsFromStore()
        }
        .sheet(isPresented: $ui.showNewSessionSheet) {
            ColabNewSessionSheet(store: store) {
                ui.showNewSessionSheet = false
            }
        }
        .confirmationDialog(
            "确认清空全部使用历史？",
            isPresented: $ui.confirmClearHistory,
            titleVisibility: .visible
        ) {
            Button("清空记录", role: .destructive) {
                store.clearHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清除 MacToolbox 中保存的历史列表，不会影响 Google 账号上的实际账单或云端数据。")
        }
        .confirmationDialog(
            "确认停止会话 \(ui.pendingStopName ?? "")？",
            isPresented: Binding(
                get: { ui.pendingStopName != nil },
                set: { if !$0 { ui.pendingStopName = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("停止并结束计费", role: .destructive) {
                if let name = ui.pendingStopName {
                    ui.pendingStopName = nil
                    Task { await store.stopSession(name: name) }
                }
            }
            Button("取消", role: .cancel) { ui.pendingStopName = nil }
        } message: {
            Text("停止将立即结束计费，Runtime 内的未保存文件会被永久清空。")
        }
    }

    private func syncDraftsFromStore() {
        ui.customCLIPathDraft = store.settings.customCLIPath
        ui.balanceFloorEnabled = store.settings.guardPolicy.balanceFloor != nil
        ui.balanceFloorText = store.settings.guardPolicy.balanceFloor.map { String(format: "%.1f", $0) } ?? "10.0"
        ui.spendCapEnabled = store.settings.guardPolicy.spendCap != nil
        ui.spendCapText = store.settings.guardPolicy.spendCap.map { String(format: "%.1f", $0) } ?? "25.0"
        ui.guardSavedHint = false
    }

    // MARK: - Tab 1: 会话与概览

    private func sessionsOverviewTab(ui: ColabMainUIState) -> some View {
        Form {
            if !store.environment.state.isReady {
                accountStatusSection
            } else {
                heroBalanceAndAccountSection
            }

            if hasAlertSection {
                alertSection
            }

            sessionsSection(ui: ui)
            historySection(ui: ui)
        }
        .formStyle(.grouped)
    }

    /// 已登录时的紧凑顶部概览：大数字算力 + 消耗/可用 + 右侧账号邮箱，一屏清爽不占地方。
    private var heroBalanceAndAccountSection: some View {
        Section {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("可用算力")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if case .stale = store.usage {
                            StatusPill(text: "已过期", color: .orange)
                        }
                    }

                    switch store.usage {
                    case .known(let balance, _, _), .stale(let balance, _, _, _):
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(ColabFormatters.cu(balance))
                                .font(.system(size: 38, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("CU")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    case .unknown:
                        Text("—")
                            .font(.system(size: 38, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 14) {
                        if store.sessions.isEmpty {
                            HStack(spacing: 5) {
                                Circle().fill(Color.green).frame(width: 7, height: 7)
                                Text("当前没有计费")
                            }
                        } else {
                            Label("消耗 \(ColabFormatters.rate(store.totalEstimatedBurnRate))", systemImage: "flame")
                            Label("预计可用 \(ColabFormatters.remainingHours(store.estimatedRemainingHours))", systemImage: "hourglass")
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    if case .ready(let email) = store.environment.state {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                            Text(email ?? "已登录")
                                .font(.callout.weight(.medium))
                        }
                    }
                    Text("更新于 \(ColabFormatters.relativeUpdate(store.usage.updatedAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(store.isPollingActive ? "守护轮询中" : "空闲零轮询")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var accountStatusSection: some View {
        Section("账号与环境") {
            HStack(spacing: 12) {
                SettingsIconBadge(systemName: "person.fill", color: accountBadgeColor, size: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(accountTitle)
                        .font(.headline)
                    Text(accountSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                accountTrailingAction
            }
            .padding(.vertical, 2)

            if case .cliMissing = store.environment.state {
                copyableCommandRow("uv tool install google-colab-cli")
                copyableCommandRow("pipx install google-colab-cli")
            }
        }
    }

    private var hasAlertSection: Bool {
        store.lastError != nil || store.guardStatus.message != nil
    }

    private var alertSection: some View {
        Section("提醒") {
            if let err = store.lastError {
                HStack(alignment: .top, spacing: 8) {
                    Label {
                        Text(err).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    }
                    Spacer()
                    Button {
                        store.clearError()
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let guardMsg = store.guardStatus.message {
                let severe: Bool = {
                    if case .triggered = store.guardStatus { return true }
                    return false
                }()
                Label {
                    Text(guardMsg).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: severe ? "shield.slash.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(severe ? .red : .orange)
                }
            }
        }
    }

    private func sessionsSection(ui: ColabMainUIState) -> some View {
        Section("运行中的会话（\(store.sessions.count)）") {
            if store.sessions.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "moon.zzz")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("当前没有运行中的 Colab 会话")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if store.environment.state.isReady {
                        Button {
                            ui.showNewSessionSheet = true
                        } label: {
                            Label("新建会话", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                ForEach(store.sessions) { runtime in
                    sessionRow(runtime, ui: ui)
                }
            }
        }
    }

    private func sessionRow(_ runtime: ColabRuntime, ui: ColabMainUIState) -> some View {
        let tint = ColabFormatters.tint(for: runtime.accelerator)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.18))
                Image(systemName: ColabFormatters.icon(for: runtime.accelerator))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(runtime.name)
                        .font(.body.weight(.medium))
                    if runtime.highRAM {
                        StatusPill(text: "高内存", color: .purple)
                    }
                    if !runtime.managedByApp {
                        StatusPill(text: "外部", color: .orange)
                    }
                }

                HStack(spacing: 6) {
                    Text("\(runtime.accelerator.displayName) · \(ColabFormatters.cuDetailed(runtime.estimatedBurnRatePerHour)) CU/h")
                    if let region = runtime.region {
                        Text("· \(region)")
                    }
                    if let stopAt = runtime.autoStopAt, stopAt > Date() {
                        Text("· 剩余")
                        Text(stopAt, style: .timer)
                    }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Button {
                store.selectSession(runtime.name)
                ui.activeTab = .workbench
            } label: {
                Label("脚本", systemImage: "play.rectangle")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("选中此会话并打开脚本工作台")

            Button {
                Task { await store.openInBrowser(sessionName: runtime.name) }
            } label: {
                Label("浏览器", systemImage: "safari")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                store.openSSHTerminal(sessionName: runtime.name)
            } label: {
                Label("SSH", systemImage: "terminal")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Menu {
                if runtime.managedByApp {
                    Button("延长 2 小时") {
                        Task { await store.extendAutoStop(sessionName: runtime.name, additionalMinutes: 120) }
                    }
                    .disabled(store.isMutating)
                }
                Button("停止并结束计费…", role: .destructive) {
                    ui.pendingStopName = runtime.name
                }
                .disabled(store.isMutating)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 3)
    }

    private func historySection(ui: ColabMainUIState) -> some View {
        let totalCount = store.history.count
        let totalDuration = store.history.reduce(0.0) { $0 + $1.durationSeconds }
        let totalSpent = store.history.reduce(0.0) { $0 + $1.estimatedSpentCU }
        let visibleEntries = ui.showAllHistory ? store.history : Array(store.history.prefix(5))

        return Section {
            if store.history.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                    Text("暂无已结束的会话记录")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(visibleEntries) { entry in
                    historyRow(entry)
                }

                if totalCount > 5 {
                    Button {
                        ui.showAllHistory.toggle()
                    } label: {
                        HStack {
                            Spacer()
                            Text(ui.showAllHistory ? "收起历史" : "展开全部（共 \(totalCount) 条）")
                                .font(.callout)
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            HStack {
                Text("使用历史")
                Spacer()
                if totalCount > 0 {
                    Text("共 \(totalCount) 次 · \(ColabFormatters.duration(totalDuration)) · 约 \(ColabFormatters.cu(totalSpent)) CU")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("清空") {
                        ui.confirmClearHistory = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                }
            }
        }
    }

    private func historyRow(_ entry: ColabSessionHistoryEntry) -> some View {
        let tint = ColabFormatters.tint(for: entry.accelerator)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: ColabFormatters.icon(for: entry.accelerator))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.sessionName)
                        .font(.body.weight(.medium))
                    StatusPill(text: entry.accelerator.displayName, color: tint)
                    if entry.highRAM {
                        StatusPill(text: "高内存", color: .purple)
                    }
                    if entry.mountedDrive {
                        StatusPill(text: "网盘", color: .blue)
                    }
                    if entry.executionCount > 0 {
                        StatusPill(text: "脚本 ×\(entry.executionCount)", color: .gray)
                    }
                }

                HStack(spacing: 6) {
                    Text(ColabFormatters.timeRange(start: entry.startedAt, end: entry.endedAt))
                    Text("·")
                    Text(ColabFormatters.duration(entry.durationSeconds))
                    Text("·")
                    Text(entry.endReason)
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text("~\(ColabFormatters.cuDetailed(entry.estimatedSpentCU)) CU")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text("估算消耗")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button {
                store.deleteHistoryEntry(id: entry.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .help("删除此条历史记录")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Tab 3: 守护与配置

    private func guardAndSettingsTab(ui: ColabMainUIState) -> some View {
        @Bindable var ui = ui
        return Form {
            accountStatusSection

            Section {
                Picker("默认自动停止", selection: Binding(
                    get: { store.settings.guardPolicy.defaultAutoStopMinutes },
                    set: { val in store.updateSettings { $0.guardPolicy.defaultAutoStopMinutes = val } }
                )) {
                    Text("30 分钟").tag(30)
                    Text("1 小时").tag(60)
                    Text("2 小时").tag(120)
                    Text("4 小时").tag(240)
                    Text("8 小时").tag(480)
                }

                HStack {
                    Toggle("余额下限", isOn: $ui.balanceFloorEnabled)
                    Spacer()
                    TextField("", text: $ui.balanceFloorText, prompt: Text("10.0"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .disabled(!ui.balanceFloorEnabled)
                    Text("CU").foregroundStyle(.secondary)
                }

                HStack {
                    Toggle("花费上限", isOn: $ui.spendCapEnabled)
                    Spacer()
                    TextField("", text: $ui.spendCapText, prompt: Text("25.0"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .disabled(!ui.spendCapEnabled)
                    Text("CU").foregroundStyle(.secondary)
                }

                Toggle(
                    "触发时自动停止本应用创建的会话",
                    isOn: Binding(
                        get: { store.settings.guardPolicy.autoStopOnTrigger },
                        set: { val in store.updateSettings { $0.guardPolicy.autoStopOnTrigger = val } }
                    )
                )

                Stepper(
                    "活跃会话轮询间隔：\(store.settings.guardPolicy.activePollIntervalSeconds) 秒",
                    value: Binding(
                        get: { store.settings.guardPolicy.activePollIntervalSeconds },
                        set: { val in store.updateSettings { $0.guardPolicy.activePollIntervalSeconds = val } }
                    ),
                    in: 15...300,
                    step: 15
                )

                HStack {
                    if ui.guardSavedHint {
                        Label("已保存", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    Button("保存") {
                        let floor = ui.balanceFloorEnabled ? Double(ui.balanceFloorText) : nil
                        let cap = ui.spendCapEnabled ? Double(ui.spendCapText) : nil
                        store.updateSettings {
                            $0.guardPolicy.balanceFloor = floor
                            $0.guardPolicy.spendCap = cap
                        }
                        ui.guardSavedHint = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Text("费用守护")
            } footer: {
                Text("远端自动停止在 Runtime 内部运行，即使关闭 MacToolbox 或电脑休眠仍会到期停机；本地余额下限与花费上限仅在有活跃会话时按间隔轮询，空闲时不轮询、不耗电。")
            }

            Section("Colab CLI") {
                LabeledContent("路径") {
                    Text(store.environment.cliPath ?? "未检测到")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(store.environment.cliPath == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                }

                LabeledContent("版本") {
                    Text(store.environment.cliVersion ?? "—")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    TextField("", text: $ui.customCLIPathDraft, prompt: Text("自定义路径（留空自动检测）"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                    Button("应用") {
                        store.updateSettings {
                            $0.customCLIPath = ui.customCLIPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private var accountBadgeColor: Color {
        switch store.environment.state {
        case .ready: return .blue
        case .notSignedIn: return .orange
        case .cliMissing, .error: return .red
        case .unknown: return .gray
        }
    }

    private var accountTitle: String {
        switch store.environment.state {
        case .ready(let email): return email ?? "Google Colab 已登录"
        case .notSignedIn: return "尚未登录 Google 账号"
        case .cliMissing: return "未安装 Colab CLI"
        case .error: return "环境检测失败"
        case .unknown: return "正在检测环境…"
        }
    }

    private var accountSubtitle: String {
        switch store.environment.state {
        case .ready: return "已连接本机 Colab CLI"
        case .notSignedIn: return "点击登录后会打开终端，按提示在浏览器授权并粘贴授权码即可自动完成。"
        case .cliMissing: return "请先安装 google-colab-cli，完成后点击右侧重新检测。"
        case .error(let msg): return msg
        case .unknown: return "正在检查本机 colab CLI 与登录状态"
        }
    }

    @ViewBuilder
    private var accountTrailingAction: some View {
        switch store.environment.state {
        case .notSignedIn:
            if store.isAwaitingLogin {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("等待授权…").font(.callout).foregroundStyle(.secondary)
                    Button("取消") { store.cancelLogin() }.buttonStyle(.bordered)
                }
            } else {
                Button("登录") { store.beginLogin() }.buttonStyle(.borderedProminent)
            }
        case .ready, .cliMissing, .error, .unknown:
            Button("重新检测") {
                Task { await store.refreshAll(checkEnv: true) }
            }
            .buttonStyle(.bordered)
            .disabled(store.isRefreshing)
        }
    }

    private func copyableCommandRow(_ command: String) -> some View {
        HStack {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button("复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}
