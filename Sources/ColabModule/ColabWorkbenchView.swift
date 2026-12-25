import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import ColabCore
import ToolboxCore

@MainActor
@Observable
private final class WorkbenchUIState: ObservableObject {
    var selectedCategory: String = ""
    /// 按场景分类共享的输入/输出路径草稿（同场景下冒烟、全书转换、验货只需填一次）。
    var categoryInputPaths: [String: String] = [:]
    var categoryOutputPaths: [String: String] = [:]
    /// 在 MinerU 场景下，手动单步卡片默认折叠，突出顶部「一键全自动转换」主入口。
    var showManualMinerUSteps: Bool = false

    // 本地零算力 Markdown 解包状态
    var isUnpacking: Bool = false
    var unpackResult: MarkdownUnpackResult?
    var unpackError: String?

    // 添加自定义脚本弹窗
    var showAddScriptSheet: Bool = false
    var newScriptName: String = ""
    var newScriptSummary: String = ""
    var newScriptCategory: String = ""
    var newScriptCommand: String = ""
    var newScriptHasPaths: Bool = false
    var newScriptDefaultInput: String = "/content/drive/MyDrive/input"
    var newScriptDefaultOutput: String = "/content/drive/MyDrive/output"
}

/// 第二个标签页：「脚本工作台」
/// - 顶部固定：目标会话下拉选择 + 两个常驻环境工具（挂载网盘、检查 GPU 与网盘）
/// - 下方主区：按场景分类隔离的工作流视图（PDF 转换、语音克隆、自定义等互不堆叠）
struct ColabWorkbenchView: View {
    @Bindable var store: ColabStore
    @Bindable var minerUAutomation: MinerUAutomationController
    let onRequestNewSession: @MainActor () -> Void

    @StateObject private var ui = WorkbenchUIState()

    var body: some View {
        @Bindable var ui = ui
        VStack(spacing: 0) {
            pinnedHeaderBar
            Divider()
            workflowSection(ui: ui)
        }
        .onAppear {
            syncWorkbenchState()
        }
        .onChange(of: store.scripts.count) { _, _ in
            syncWorkbenchState()
        }
        .sheet(isPresented: $ui.showAddScriptSheet) {
            addCustomScriptSheet(ui: ui)
        }
    }

    private func syncWorkbenchState() {
        let categories = store.workflowCategories
        if ui.selectedCategory.isEmpty || !categories.contains(ui.selectedCategory) {
            ui.selectedCategory = categories.first ?? ""
        }
        for category in categories {
            let scriptsInCat = store.workflowScripts(in: category)
            if let firstPathScript = scriptsInCat.first(where: \.acceptsPaths) {
                if ui.categoryInputPaths[category] == nil {
                    ui.categoryInputPaths[category] = firstPathScript.defaultInputPath ?? ""
                }
                if ui.categoryOutputPaths[category] == nil {
                    ui.categoryOutputPaths[category] = firstPathScript.defaultOutputPath ?? ""
                }
            }
        }
    }

    // MARK: - 顶部固定区：目标会话下拉 + 挂载与检查常驻卡片

    private var pinnedHeaderBar: some View {
        let target = store.selectedSession
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("目标会话")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)

                if let target {
                    Picker("", selection: Binding(
                        get: { target.name },
                        set: { store.selectSession($0) }
                    )) {
                        ForEach(store.sessions) { s in
                            Text("\(s.name)  ·  \(s.accelerator.displayName)")
                                .tag(s.name)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 280)

                    Spacer()

                    Button {
                        Task { await store.openInBrowser(sessionName: target.name) }
                    } label: {
                        Label("浏览器", systemImage: "safari")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.openSSHTerminal(sessionName: target.name)
                    } label: {
                        Label("SSH", systemImage: "terminal")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Text("当前没有运行中的会话")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        onRequestNewSession()
                    } label: {
                        Label("新建会话", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!store.environment.state.isReady)
                }
            }

            HStack(spacing: 10) {
                ForEach(store.pinnedScripts) { script in
                    pinnedToolCard(script, targetSession: target)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    private func pinnedToolCard(_ script: ColabScript, targetSession: ColabRuntime?) -> some View {
        HStack(spacing: 10) {
            SettingsIconBadge(
                systemName: script.icon,
                color: scriptColor(script.tintName),
                size: 28
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(script.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(script.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button("运行") {
                guard let target = targetSession else { return }
                store.runScript(script, on: target.name)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(targetSession == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 下方主区：按场景隔离的功能工作流

    private func workflowSection(ui: WorkbenchUIState) -> some View {
        let categories = store.workflowCategories
        let activeCategory = categories.contains(ui.selectedCategory) ? ui.selectedCategory : (categories.first ?? "")
        let activeScripts = store.workflowScripts(in: activeCategory)
        let target = store.selectedSession
        let categoryUsesPaths = activeScripts.contains(where: \.acceptsPaths)

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categories, id: \.self) { category in
                            let selected = (category == activeCategory)
                            Button {
                                ui.selectedCategory = category
                            } label: {
                                Text(category)
                                    .font(.callout.weight(selected ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule()
                                            .fill(selected ? Color.accentColor : Color.primary.opacity(0.06))
                                    )
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    ui.newScriptCategory = activeCategory.isEmpty ? "自定义" : activeCategory
                    ui.showAddScriptSheet = true
                } label: {
                    Label("添加脚本", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if activeCategory == ColabScript.mineruCategory {
                        MinerUAutomationPanel(store: store, automation: minerUAutomation)

                        DisclosureGroup(
                            "手动单步工具与本地解包（展开）",
                            isExpanded: Binding(
                                get: { ui.showManualMinerUSteps },
                                set: { ui.showManualMinerUSteps = $0 }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                if categoryUsesPaths {
                                    sharedPathsCard(category: activeCategory, ui: ui)
                                }
                                ForEach(activeScripts) { script in
                                    workflowScriptCard(
                                        script,
                                        category: activeCategory,
                                        targetSession: target,
                                        ui: ui
                                    )
                                }
                                localMarkdownUnpackerCard(ui: ui)
                            }
                            .padding(.top, 8)
                        }
                        .font(.callout.weight(.medium))
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(0.03))
                        )
                    } else {
                        if categoryUsesPaths {
                            sharedPathsCard(category: activeCategory, ui: ui)
                        }

                        if activeScripts.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text("该场景下还没有脚本")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Button("添加脚本") {
                                    ui.newScriptCategory = activeCategory.isEmpty ? "自定义" : activeCategory
                                    ui.showAddScriptSheet = true
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                        } else {
                            ForEach(activeScripts) { script in
                                workflowScriptCard(
                                    script,
                                    category: activeCategory,
                                    targetSession: target,
                                    ui: ui
                                )
                            }
                        }
                    }

                    Text("提示：点右上角「添加脚本」并填入新场景名（如「语音克隆」「大模型推理」），会自动创建独立标签页，互不堆叠。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
    }

    /// 同一场景下所有步骤共用的输入/输出路径配置卡（只填一次，全流程自动联动）。
    private func sharedPathsCard(category: String, ui: WorkbenchUIState) -> some View {
        let isMinerU = (category == ColabScript.mineruCategory)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("目标文件设置", systemImage: "folder.badge.gearshape")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(isMinerU ? "文件名建议不含空格和 + 号" : "供本场景所有步骤共用")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text(isMinerU ? "输入 PDF" : "输入路径")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .leading)
                    TextField(
                        "",
                        text: Binding(
                            get: { ui.categoryInputPaths[category] ?? "" },
                            set: { ui.categoryInputPaths[category] = $0 }
                        ),
                        prompt: Text("/content/drive/MyDrive/mineru_in/book.pdf")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                }
                GridRow {
                    Text("网盘输出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .leading)
                    TextField(
                        "",
                        text: Binding(
                            get: { ui.categoryOutputPaths[category] ?? "" },
                            set: { ui.categoryOutputPaths[category] = $0 }
                        ),
                        prompt: Text("/content/drive/MyDrive/mineru_out")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.accentColor.opacity(0.18), lineWidth: 1)
        )
    }

    private func workflowScriptCard(
        _ script: ColabScript,
        category: String,
        targetSession: ColabRuntime?,
        ui: WorkbenchUIState
    ) -> some View {
        HStack(spacing: 12) {
            SettingsIconBadge(
                systemName: script.icon,
                color: scriptColor(script.tintName),
                size: 32
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(script.name)
                    .font(.body.weight(.semibold))
                Text(script.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if !script.isBuiltIn {
                Button(role: .destructive) {
                    store.deleteCustomScript(id: script.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("删除自定义脚本")
            }

            Button("运行") {
                guard let target = targetSession else { return }
                let inPath = ui.categoryInputPaths[category] ?? script.defaultInputPath ?? ""
                let outPath = ui.categoryOutputPaths[category] ?? script.defaultOutputPath ?? ""
                if script.acceptsPaths {
                    store.updateCategoryPaths(category: category, inputPath: inPath, outputPath: outPath)
                }
                store.runScript(script, on: target.name, inputPath: inPath, outputPath: outPath)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(targetSession == nil)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 本地零算力 Markdown 解包面板（无需开机即可使用）

    private func localMarkdownUnpackerCard(ui: WorkbenchUIState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SettingsIconBadge(systemName: "archivebox.fill", color: .green, size: 32)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("6. 本地解包（NotebookLM 版 + 独立插图阅读版）")
                            .font(.body.weight(.semibold))
                        StatusPill(text: "本地零算力", color: .green)
                    }
                    Text("无需开机：选择从网盘下载到本地的 .md 文件，一键分离 Base64 图片并生成小体积 NotebookLM 纯文本版。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button {
                    pickAndUnpackMarkdown(ui: ui)
                } label: {
                    if ui.isUnpacking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("解包中…")
                        }
                    } else {
                        Text("选择 .md 解包")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(ui.isUnpacking)
            }

            if let err = ui.unpackError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let result = ui.unpackResult {
                Divider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            "解包完成：已提取 \(result.extractedImageCount) 张插图",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)

                        Text("NotebookLM 版：\(result.notebookLMURL.lastPathComponent)（\(max(1, result.notebookLMBytes / 1024)) KB）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("独立插图阅读版：\(result.readingDirectoryURL.lastPathComponent)/\(result.readingMarkdownURL.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            result.notebookLMURL,
                            result.readingMarkdownURL
                        ])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.green.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.green.opacity(0.2), lineWidth: 1)
        )
    }

    private func pickAndUnpackMarkdown(ui: WorkbenchUIState) {
        let panel = NSOpenPanel()
        panel.title = "选择 MinerU 导出的 Markdown 文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType, .plainText]
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        ui.isUnpacking = true
        ui.unpackError = nil
        Task {
            do {
                let res = try await Task.detached(priority: .userInitiated) {
                    try MarkdownUnpacker.unpack(sourceURL: url)
                }.value
                ui.unpackResult = res
                ui.isUnpacking = false
            } catch {
                ui.unpackError = error.localizedDescription
                ui.isUnpacking = false
            }
        }
    }

    // MARK: - 添加自定义脚本 / 新建场景 Sheet

    private func addCustomScriptSheet(ui: WorkbenchUIState) -> some View {
        @Bindable var ui = ui
        return VStack(spacing: 0) {
            HStack {
                Text("添加自定义脚本")
                    .font(.headline)
                Spacer()
                Button {
                    ui.showAddScriptSheet = false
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
                Section("基本与分组") {
                    TextField("所属场景", text: $ui.newScriptCategory, prompt: Text("如：语音克隆 / PDF 转换 · MinerU"))
                    TextField("脚本名称", text: $ui.newScriptName, prompt: Text("例如：1. 安装 F5-TTS"))
                    TextField("简短说明", text: $ui.newScriptSummary, prompt: Text("说明这个步骤会做什么"))
                }

                Section {
                    Toggle("包含输入/输出路径参数", isOn: $ui.newScriptHasPaths)
                    if ui.newScriptHasPaths {
                        TextField("默认输入路径", text: $ui.newScriptDefaultInput)
                            .font(.system(.callout, design: .monospaced))
                        TextField("默认输出目录", text: $ui.newScriptDefaultOutput)
                            .font(.system(.callout, design: .monospaced))
                    }
                } footer: {
                    if ui.newScriptHasPaths {
                        Text("在下方命令中可用 {{INPUT_PATH}} 和 {{OUTPUT_PATH}} 引用你填写的路径。")
                    }
                }

                Section("远端 Bash 命令（将在选中 Colab 会话上运行）") {
                    TextEditor(text: $ui.newScriptCommand)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 96)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    ui.showAddScriptSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    let targetCategory = ui.newScriptCategory.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalCategory = targetCategory.isEmpty ? "自定义" : targetCategory
                    store.addCustomScript(
                        name: ui.newScriptName,
                        summary: ui.newScriptSummary,
                        category: finalCategory,
                        command: ui.newScriptCommand,
                        defaultInputPath: ui.newScriptHasPaths ? ui.newScriptDefaultInput : nil,
                        defaultOutputPath: ui.newScriptHasPaths ? ui.newScriptDefaultOutput : nil
                    )
                    if ui.newScriptHasPaths {
                        ui.categoryInputPaths[finalCategory] = ui.newScriptDefaultInput
                        ui.categoryOutputPaths[finalCategory] = ui.newScriptDefaultOutput
                    }
                    ui.selectedCategory = finalCategory
                    ui.newScriptName = ""
                    ui.newScriptSummary = ""
                    ui.newScriptCommand = ""
                    ui.newScriptHasPaths = false
                    ui.showAddScriptSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    ui.newScriptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    ui.newScriptCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 500, height: 480)
    }

    private func scriptColor(_ name: String) -> Color {
        switch name {
        case "blue": return .blue
        case "purple": return .purple
        case "orange": return .orange
        case "green": return .green
        default: return .gray
        }
    }
}
