import Observation
import SwiftUI
import ColabCore
import ToolboxCore

@MainActor
@Observable
private final class MinerUPanelUIState: ObservableObject {
    var showLogs: Bool = false
}

/// 专用于「PDF 转换 · MinerU」场景的 Google Drive 端到端全自动转换面板。
struct MinerUAutomationPanel: View {
    @Bindable var store: ColabStore
    @Bindable var automation: MinerUAutomationController
    @StateObject private var ui = MinerUPanelUIState()

    var body: some View {
        @Bindable var ui = ui
        let isRunning = automation.phase.isActive

        VStack(alignment: .leading, spacing: 14) {
            // 顶部标题与状态徽标
            HStack(spacing: 12) {
                SettingsIconBadge(systemName: "sparkles", color: .orange, size: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("MinerU 全自动转换（网盘进 · 网盘出）")
                            .font(.headline)
                        phaseBadge
                    }
                    Text("自动申请或复用 A100/L4 → 下载模型到 Colab 本地盘 → 转换并直接产出文字版 PDF 与 NotebookLM MD 回网盘 → 自动停机止损")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)
            }

            Divider()

            // 网盘路径与策略设置
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("网盘输入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                    TextField(
                        "",
                        text: Binding(
                            get: { automation.config.driveInputPath },
                            set: { val in
                                var c = automation.config
                                c.driveInputPath = val
                                automation.saveConfig(c)
                            }
                        ),
                        prompt: Text("/content/drive/MyDrive/mineru_in（单本 .pdf 或文件夹均可）")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .disabled(isRunning)
                }

                GridRow {
                    Text("网盘输出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                    TextField(
                        "",
                        text: Binding(
                            get: { automation.config.driveOutputDir },
                            set: { val in
                                var c = automation.config
                                c.driveOutputDir = val
                                automation.saveConfig(c)
                            }
                        ),
                        prompt: Text("/content/drive/MyDrive/mineru_out")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .disabled(isRunning)
                }

                GridRow {
                    Text("GPU 策略")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                    HStack(spacing: 12) {
                        Picker("", selection: Binding(
                            get: { automation.config.gpuPreference },
                            set: { val in
                                var c = automation.config
                                c.gpuPreference = val
                                automation.saveConfig(c)
                            }
                        )) {
                            ForEach(MinerUGPUPreference.allCases) { pref in
                                Text(pref.displayName).tag(pref)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 210)
                        .disabled(isRunning)

                        if let existing = store.selectedSession,
                           existing.accelerator == .a100 || existing.accelerator == .l4 || existing.accelerator == .h100 {
                            StatusPill(text: "将复用 \(existing.name)", color: .green)
                        } else {
                            Text("未开机时自动申请")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }

            // 核心开关（2x2 紧凑网格）
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Toggle("同时导出文字版 PDF（含中文与公式）", isOn: Binding(
                        get: { automation.config.exportSearchablePDF },
                        set: { val in
                            var c = automation.config
                            c.exportSearchablePDF = val
                            automation.saveConfig(c)
                        }
                    ))
                    Toggle("先做 10 页冒烟校验", isOn: Binding(
                        get: { automation.config.runSmokeTest },
                        set: { val in
                            var c = automation.config
                            c.runSmokeTest = val
                            automation.saveConfig(c)
                        }
                    ))
                }
                GridRow {
                    Toggle("全部完成后自动停止 GPU 止损", isOn: Binding(
                        get: { automation.config.autoStopOnSuccess },
                        set: { val in
                            var c = automation.config
                            c.autoStopOnSuccess = val
                            automation.saveConfig(c)
                        }
                    ))
                    Toggle("失败时也自动停止 GPU", isOn: Binding(
                        get: { automation.config.autoStopOnFailure },
                        set: { val in
                            var c = automation.config
                            c.autoStopOnFailure = val
                            automation.saveConfig(c)
                        }
                    ))
                }
            }
            .font(.callout)
            .disabled(isRunning)

            // 6 阶段步骤进度指示条（非 idle 时显示）
            if automation.phase != .idle {
                Divider()
                stageStepperRow
                statusDetailBanner
            }

            // 可折叠实时日志
            if !automation.logLines.isEmpty {
                DisclosureGroup("运行日志（\(automation.logLines.count) 条）", isExpanded: $ui.showLogs) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(automation.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 150)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
                .font(.caption.weight(.medium))
            }

            // 底部主操作栏
            HStack(spacing: 10) {
                if let gpu = automation.liveGPUInfo {
                    Label(gpu, systemImage: "memorychip")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isRunning {
                    Button("仅中止（保留 GPU）") {
                        automation.cancel(stopGPU: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Button("中止并停止 GPU", role: .destructive) {
                        automation.cancel(stopGPU: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.regular)
                } else {
                    if automation.phase != .idle {
                        Button("重置状态") {
                            automation.reset()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        ui.showLogs = false
                        automation.start()
                    } label: {
                        Label("一键开始全自动转换", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(
                        !store.environment.state.isReady ||
                        automation.config.driveInputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        automation.config.driveOutputDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.accentColor.opacity(isRunning ? 0.45 : 0.16), lineWidth: isRunning ? 1.5 : 1)
        )
    }

    @ViewBuilder
    private var phaseBadge: some View {
        switch automation.phase {
        case .idle:
            EmptyView()
        case .running:
            StatusPill(text: "运行中", color: .blue)
        case .waitingDriveAuth:
            StatusPill(text: "等待网盘授权", color: .orange)
        case .completed:
            StatusPill(text: "已完成", color: .green)
        case .failed:
            StatusPill(text: "已中止", color: .red)
        case .cancelled:
            StatusPill(text: "已取消", color: .gray)
        }
    }

    private var stageStepperRow: some View {
        let currentRaw: Int = {
            switch automation.phase {
            case .running(let stage, _): return stage.rawValue
            case .waitingDriveAuth: return MinerUStage.mountDrive.rawValue
            case .completed: return MinerUStage.allCases.count + 1
            case .failed(let stage, _, _): return stage.rawValue
            case .idle, .cancelled: return 0
            }
        }()
        let isFailed: Bool = {
            if case .failed = automation.phase { return true }
            return false
        }()

        return HStack(spacing: 6) {
            ForEach(MinerUStage.allCases) { stage in
                let isDone = stage.rawValue < currentRaw
                let isCurrent = stage.rawValue == currentRaw
                let dotColor: Color = {
                    if isDone { return .green }
                    if isCurrent { return isFailed ? .red : .accentColor }
                    return .secondary.opacity(0.35)
                }()

                HStack(spacing: 4) {
                    Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "circle.inset.filled" : "circle"))
                        .font(.caption2)
                        .foregroundStyle(dotColor)
                    Text(stage.title)
                        .font(.caption2.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent || isDone ? .primary : .secondary)
                        .lineLimit(1)
                }
                if stage != MinerUStage.allCases.last {
                    Spacer(minLength: 2)
                }
            }
        }
    }

    @ViewBuilder
    private var statusDetailBanner: some View {
        switch automation.phase {
        case .running(_, let detail):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(detail)
                    .font(.callout)
                Spacer()
                if automation.totalBooks > 0 {
                    Text("\(automation.currentBookIndex)/\(automation.totalBooks) 本")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))

        case .waitingDriveAuth(let session):
            HStack(alignment: .top, spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("等待你在终端 / 浏览器中完成 Google Drive 授权（会话 \(session)）")
                        .font(.callout.weight(.medium))
                    Text("授权完成后无需点任何按钮，MacToolbox 会在几秒内自动检测到网盘并无缝继续后续全部步骤。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))

        case .completed(let outputs, let stoppedGPU):
            VStack(alignment: .leading, spacing: 6) {
                Label(
                    "全部完成：已同步 \(outputs.count) 本书到 Google Drive\(stoppedGPU ? "，GPU 已自动停止" : "（GPU 仍在运行，请注意手动停机）")",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)

                ForEach(outputs) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("• \(item.bookName)（纯文本 \(item.pureTextKB) KB · \(item.imageCount) 张插图）")
                            .font(.caption.weight(.medium))
                        Text("  MD：\(item.driveMarkdownPath)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let pdf = item.drivePDFPath {
                            Text("  PDF：\(pdf)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.1)))

        case .failed(_, let message, let stoppedGPU):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(stoppedGPU ? "已自动停止 GPU 实例止损。" : "GPU 实例未自动停止，请确认是否需要手动停机或重试。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.1)))

        case .cancelled(let stoppedGPU):
            Text(stoppedGPU ? "任务已取消，并已停止 GPU 实例。" : "任务已取消，当前 GPU 会话继续保留。")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .idle:
            EmptyView()
        }
    }
}
