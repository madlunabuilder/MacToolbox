import Observation
import SwiftUI
import ColabCore
import ToolboxCore

@MainActor
@Observable
private final class PopoverUIState: ObservableObject {
    var pendingStopName: String?
}

/// 菜单栏弹出面板：贴近 macOS 控制中心风格的简洁视图。
public struct ColabPopoverView: View {
    @Bindable var store: ColabStore
    let openMainWindow: @MainActor () -> Void

    @StateObject private var ui = PopoverUIState()

    public init(store: ColabStore, openMainWindow: @escaping @MainActor () -> Void) {
        self.store = store
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            contentBody
        }
        .padding(14)
        .frame(width: 320)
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
            Button("取消", role: .cancel) {
                ui.pendingStopName = nil
            }
        } message: {
            Text("停止后将立即结束该 Runtime 计费，但未保存到外部存储的临时文件和模型会被清空。")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Colab")
                    .font(.headline)
                if case .ready(let email) = store.environment.state, let email, !email.isEmpty {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 18, height: 18)
            } else {
                Button {
                    Task { await store.refreshAll(checkEnv: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("刷新状态")
            }
        }
    }

    // MARK: - Body by Environment State

    @ViewBuilder
    private var contentBody: some View {
        switch store.environment.state {
        case .cliMissing:
            emptyState(
                icon: "shippingbox",
                title: "未安装 Colab CLI",
                message: "请先安装 google-colab-cli，再回到这里管理你的会话与算力。"
            ) {
                Button("查看安装方法") {
                    openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

        case .notSignedIn:
            VStack(spacing: 12) {
                if let err = store.lastError {
                    alertRow(text: err, tint: .red, icon: "exclamationmark.octagon.fill", dismissable: true)
                }

                emptyState(
                    icon: "person.crop.circle.badge.questionmark",
                    title: "尚未登录 Google 账号",
                    message: "点击登录后会打开终端，按提示在浏览器完成授权。"
                ) {
                    if store.isAwaitingLogin {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("等待你在终端完成授权…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Button("取消") {
                                store.cancelLogin()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Button {
                            store.beginLogin()
                        } label: {
                            Text("登录")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
            }

        case .error(let msg):
            emptyState(
                icon: "exclamationmark.triangle",
                title: "环境检测失败",
                message: msg
            ) {
                Button("重试") {
                    Task { await store.refreshAll(checkEnv: true) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

        case .unknown:
            HStack {
                Spacer()
                ProgressView()
                    .padding(.vertical, 28)
                Spacer()
            }

        case .ready:
            readyContent
        }
    }

    private func emptyState<Action: View>(
        icon: String,
        title: String,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
    }

    // MARK: - Ready Content

    private var readyContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            balanceCard

            if let err = store.lastError {
                alertRow(text: err, tint: .red, icon: "exclamationmark.octagon.fill", dismissable: true)
            } else if let guardMsg = store.guardStatus.message {
                let severe: Bool = {
                    if case .triggered = store.guardStatus { return true }
                    return false
                }()
                alertRow(
                    text: guardMsg,
                    tint: severe ? .red : .orange,
                    icon: severe ? "shield.slash.fill" : "exclamationmark.triangle.fill",
                    dismissable: false
                )
            }

            sessionsSection

            quickCreateBar
        }
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("可用算力")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if case .stale = store.usage {
                    StatusPill(text: "已过期", color: .orange)
                }
            }

            switch store.usage {
            case .known(let balance, _, _), .stale(let balance, _, _, _):
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(ColabFormatters.cu(balance))
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("CU")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            case .unknown:
                VStack(alignment: .leading, spacing: 2) {
                    Text("—")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text("暂时无法获取余额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.sessions.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("当前没有计费")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 14) {
                    Label("消耗 \(ColabFormatters.rate(store.totalEstimatedBurnRate))", systemImage: "flame")
                    Label("约可用 \(ColabFormatters.remainingHours(store.estimatedRemainingHours))", systemImage: "hourglass")
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func alertRow(text: String, tint: Color, icon: String, dismissable: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if dismissable {
                Button {
                    store.clearError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("关闭提示")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.12))
        )
    }

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("运行中 · \(store.sessions.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if store.sessions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz")
                        .foregroundStyle(.secondary)
                    Text("没有运行中的会话")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 6)
            } else if store.sessions.count > 3 {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.sessions) { runtime in
                            sessionCard(runtime)
                        }
                    }
                }
                .frame(maxHeight: 240)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.sessions) { runtime in
                        sessionCard(runtime)
                    }
                }
            }
        }
    }

    private func sessionCard(_ runtime: ColabRuntime) -> some View {
        let tint = ColabFormatters.tint(for: runtime.accelerator)
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.18))
                Image(systemName: ColabFormatters.icon(for: runtime.accelerator))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(runtime.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("\(runtime.accelerator.rawValue) · \(ColabFormatters.cuDetailed(runtime.estimatedBurnRatePerHour)) CU/h")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !runtime.managedByApp {
                StatusPill(text: "外部", color: .orange)
            } else if let stopAt = runtime.autoStopAt, stopAt > Date() {
                HStack(spacing: 3) {
                    Image(systemName: runtime.watchdogActive ? "shield.checkered" : "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(runtime.watchdogActive ? .green : .orange)
                    Text(stopAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .help(runtime.watchdogActive ? "远端自动停止倒计时" : "远端守护未确认")
            }

            Menu {
                Button {
                    Task { await store.openInBrowser(sessionName: runtime.name) }
                } label: {
                    Label("在浏览器中打开", systemImage: "safari")
                }

                Button {
                    store.openSSHTerminal(sessionName: runtime.name)
                } label: {
                    Label("SSH 终端", systemImage: "terminal")
                }

                Menu("运行脚本") {
                    ForEach(store.pinnedScripts) { script in
                        Button {
                            store.runScript(script, on: runtime.name)
                        } label: {
                            Label(script.name, systemImage: script.icon)
                        }
                    }

                    ForEach(store.workflowCategories, id: \.self) { category in
                        Menu(category) {
                            ForEach(store.workflowScripts(in: category)) { script in
                                Button {
                                    store.runScript(script, on: runtime.name)
                                } label: {
                                    Label(script.name, systemImage: script.icon)
                                }
                            }
                        }
                    }
                }

                Divider()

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
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var quickCreateBar: some View {
        HStack(spacing: 6) {
            Button {
                quickStart(accelerator: store.settings.defaultAccelerator)
            } label: {
                HStack(spacing: 6) {
                    if store.isMutating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("新建 \(store.settings.defaultAccelerator.displayName) 会话")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(store.isMutating)

            Menu {
                ForEach(AcceleratorType.allCases) { accel in
                    Button("\(accel.displayName) (~\(ColabFormatters.cuDetailed(accel.referenceBurnRatePerHour)) CU/h)") {
                        quickStart(accelerator: accel)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderedButton)
            .menuIndicator(.hidden)
            .controlSize(.large)
            .fixedSize()
            .disabled(store.isMutating)
            .help("选择其他硬件规格新建会话")
        }
    }

    private func quickStart(accelerator: AcceleratorType) {
        let req = StartSessionRequest(
            name: ColabFormatters.defaultSessionName(for: accelerator),
            accelerator: accelerator,
            highRAM: store.settings.defaultHighRAM,
            autoStopMinutes: store.settings.guardPolicy.defaultAutoStopMinutes
        )
        Task { await store.startSession(req) }
    }
}
