import Observation
import SwiftUI
import ColabCore

@MainActor
@Observable
private final class NewSessionSheetUIState: ObservableObject {
    var sessionName: String = ""
    var accelerator: AcceleratorType = .t4
    var highRAM: Bool = false
    var autoStopMinutes: Int = 120
}

/// 从任意页面右上角一键弹出的原生「新建会话」表单 Sheet。
struct ColabNewSessionSheet: View {
    @Bindable var store: ColabStore
    let onDismiss: @MainActor () -> Void

    @StateObject private var ui = NewSessionSheetUIState()

    var body: some View {
        @Bindable var ui = ui
        VStack(spacing: 0) {
            HStack {
                Text("新建 Colab 会话")
                    .font(.headline)
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Form {
                Section("配置") {
                    Picker("硬件规格", selection: $ui.accelerator) {
                        ForEach(AcceleratorType.allCases) { accel in
                            Text("\(accel.displayName)  (~\(ColabFormatters.cuDetailed(accel.referenceBurnRatePerHour)) CU/h)")
                                .tag(accel)
                        }
                    }
                    .onChange(of: ui.accelerator) { _, newValue in
                        ui.sessionName = ColabFormatters.syncedSessionName(ui.sessionName, for: newValue)
                    }

                    TextField("会话名称", text: $ui.sessionName, prompt: Text("例如 colab-a100-ocr"))

                    Toggle("高内存 (High-RAM)", isOn: $ui.highRAM)

                    Picker("远端自动停止", selection: $ui.autoStopMinutes) {
                        Text("30 分钟").tag(30)
                        Text("1 小时").tag(60)
                        Text("2 小时").tag(120)
                        Text("4 小时").tag(240)
                        Text("8 小时").tag(480)
                        Text("不启用（高风险）").tag(0)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Text("预估消耗 ~\(ColabFormatters.cuDetailed(ui.accelerator.referenceBurnRatePerHour)) CU/h")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                Button("取消") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    let trimmed = ui.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalName = trimmed.isEmpty
                        ? ColabFormatters.defaultSessionName(for: ui.accelerator)
                        : trimmed
                    let req = StartSessionRequest(
                        name: finalName,
                        accelerator: ui.accelerator,
                        highRAM: ui.highRAM,
                        autoStopMinutes: ui.autoStopMinutes
                    )
                    Task {
                        let ok = await store.startSession(req)
                        if ok {
                            onDismiss()
                        }
                    }
                } label: {
                    if store.isMutating {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("启动中…")
                        }
                    } else {
                        Text("启动会话")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(store.isMutating || !store.environment.state.isReady)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 460, height: 340)
        .onAppear {
            ui.accelerator = store.settings.defaultAccelerator
            ui.highRAM = store.settings.defaultHighRAM
            ui.autoStopMinutes = store.settings.guardPolicy.defaultAutoStopMinutes
            ui.sessionName = ColabFormatters.defaultSessionName(for: ui.accelerator)
        }
    }
}
