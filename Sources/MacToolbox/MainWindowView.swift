import Observation
import SwiftUI
import ToolboxCore

private enum SidebarDestination: Hashable {
    case module(String)
    case generalSettings
}

@MainActor
@Observable
private final class MainWindowUIState: ObservableObject {
    var selection: SidebarDestination?
    var proxyEnabled: Bool = false
    var httpProxy: String = ""
    var httpsProxy: String = ""
    var noProxy: String = ""
    var proxySavedHint: Bool = false
}

/// 按需打开的主窗口：贴近 macOS 系统设置的侧边栏 + 分组表单布局。
struct MainWindowView: View {
    @Bindable var registry: ModuleRegistry
    @StateObject private var ui = MainWindowUIState()

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView {
            List(selection: $ui.selection) {
                Section("小组件") {
                    ForEach(registry.enabledModules, id: \.descriptor.id) { module in
                        Label {
                            Text(module.descriptor.title)
                        } icon: {
                            SettingsIconBadge(
                                systemName: module.descriptor.systemImage,
                                color: iconColor(for: module.descriptor.id)
                            )
                        }
                        .tag(SidebarDestination.module(module.descriptor.id))
                    }
                }

                Section("设置") {
                    Label {
                        Text("通用设置")
                    } icon: {
                        SettingsIconBadge(systemName: "gearshape.fill", color: .gray)
                    }
                    .tag(SidebarDestination.generalSettings)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 230)
        } detail: {
            detailContent(ui: ui)
                .navigationTitle(detailTitle)
                .toolbarBackground(.hidden, for: .windowToolbar)
        }
        .frame(minWidth: 760, minHeight: 560)
        .onAppear {
            syncProxyDrafts()
            if ui.selection == nil, let first = registry.activeModule {
                ui.selection = .module(first.descriptor.id)
            }
        }
    }

    private func iconColor(for moduleID: String) -> Color {
        switch moduleID {
        case "system-monitor": return .teal
        case "colab": return .orange
        default: return .blue
        }
    }

    private var detailTitle: String {
        switch ui.selection {
        case .module(let id):
            return registry.enabledModules.first(where: { $0.descriptor.id == id })?.descriptor.title ?? "MacToolbox"
        case .generalSettings:
            return "通用设置"
        case nil:
            return registry.activeModule?.descriptor.title ?? "通用设置"
        }
    }

    @ViewBuilder
    private func detailContent(ui: MainWindowUIState) -> some View {
        switch ui.selection {
        case .module(let id):
            if let mod = registry.enabledModules.first(where: { $0.descriptor.id == id }) {
                mod.makeMainView()
            } else {
                emptyModuleState
            }
        case .generalSettings:
            generalSettingsView(ui: ui)
        case nil:
            if let active = registry.activeModule {
                active.makeMainView()
            } else {
                generalSettingsView(ui: ui)
            }
        }
    }

    private var emptyModuleState: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("该模块未启用")
                .font(.headline)
            Text("可在左侧「通用设置」中重新启用。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func generalSettingsView(ui: MainWindowUIState) -> some View {
        @Bindable var ui = ui
        return Form {
            Section {
                Toggle("启用代理环境变量", isOn: $ui.proxyEnabled)

                TextField("HTTP 代理", text: $ui.httpProxy, prompt: Text("http://127.0.0.1:7890"))
                    .font(.system(.body, design: .monospaced))
                    .disabled(!ui.proxyEnabled)

                TextField("HTTPS 代理", text: $ui.httpsProxy, prompt: Text("http://127.0.0.1:7890"))
                    .font(.system(.body, design: .monospaced))
                    .disabled(!ui.proxyEnabled)

                TextField("绕过列表 (NO_PROXY)", text: $ui.noProxy, prompt: Text("localhost,127.0.0.1"))
                    .font(.system(.body, design: .monospaced))
                    .disabled(!ui.proxyEnabled)

                HStack {
                    if ui.proxySavedHint {
                        Label("已保存，后续命令立即生效", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    Button("保存") {
                        registry.updateProxy(
                            ProxyConfiguration(
                                enabled: ui.proxyEnabled,
                                httpProxy: ui.httpProxy,
                                httpsProxy: ui.httpsProxy,
                                noProxy: ui.noProxy
                            )
                        )
                        ui.proxySavedHint = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Text("网络代理")
            } footer: {
                Text("启用后，HTTP_PROXY / HTTPS_PROXY / NO_PROXY 会同时透传给本机 CLI 进程与弹出的登录终端。")
            }

            Section("应用行为") {
                Toggle(
                    "在程序坞 (Dock) 中显示应用图标",
                    isOn: Binding(
                        get: { registry.preferences.showDockIcon },
                        set: { registry.updateShowDockIcon($0) }
                    )
                )
            }

            Section {
                ForEach(registry.modules, id: \.descriptor.id) { module in
                    let id = module.descriptor.id
                    let enabled = !registry.preferences.disabledModuleIDs.contains(id)
                    Toggle(isOn: Binding(
                        get: { enabled },
                        set: { registry.setModuleEnabled(id, enabled: $0) }
                    )) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(
                                systemName: module.descriptor.systemImage,
                                color: iconColor(for: id),
                                size: 22
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(module.descriptor.title)
                                Text(module.descriptor.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("模块")
            } footer: {
                Text("停用的模块会自动停止后台任务，不占用 CPU 或内存。")
            }
        }
        .formStyle(.grouped)
    }

    private func syncProxyDrafts() {
        let p = registry.preferences.proxy
        ui.proxyEnabled = p.enabled
        ui.httpProxy = p.httpProxy
        ui.httpsProxy = p.httpsProxy
        ui.noProxy = p.noProxy
        ui.proxySavedHint = false
    }
}
