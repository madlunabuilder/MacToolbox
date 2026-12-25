import AppKit
import SwiftUI
import ColabModule
import SystemMonitorModule
import ToolboxCore

@MainActor
final class MacToolboxAppDelegate: NSObject, NSApplicationDelegate {
    weak var registry: ModuleRegistry?
    var openMainWindowAction: (@MainActor () -> Void)?
    private var didOpenInitialWindow = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        registry?.applyActivationPolicy()
        // 从 Dock / 访达启动时自动打开一次主窗口，避免用户误以为没有启动；关闭后继续驻留菜单栏。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.didOpenInitialWindow else { return }
            self.didOpenInitialWindow = true
            self.openMainWindowAction?()
        }
    }

    /// 当用户从 Dock、Spotlight 或访达再次点击应用图标时，自动打开主窗口并置顶。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindowAction?()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        registry?.stopAll()
    }
}

@main
struct MacToolboxApp: App {
    @NSApplicationDelegateAdaptor(MacToolboxAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    private let registry: ModuleRegistry
    private let systemMonitor: SystemMonitorToolboxModule
    private let colabModule: ColabToolboxModule

    init() {
        let reg = ModuleRegistry()
        let sysMon = SystemMonitorToolboxModule(processHost: reg.processHost)
        let colab = ColabToolboxModule(
            processHost: reg.processHost,
            notifications: reg.notifications,
            terminal: reg.terminal
        )
        reg.register(sysMon)
        reg.register(colab)
        self.registry = reg
        self.systemMonitor = sysMon
        self.colabModule = colab
    }

    var body: some Scene {
        MenuBarExtra {
            popoverContainer
        } label: {
            menuBarLabelView
                .task {
                    bindDelegate()
                }
        }
        .menuBarExtraStyle(.window)

        Window("MacToolbox", id: "main") {
            MainWindowView(registry: registry)
                .onAppear {
                    bindDelegate()
                    registry.applyActivationPolicy(forceRegular: true)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear {
                    registry.applyActivationPolicy(forceRegular: false)
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 880, height: 620)
    }

    @ViewBuilder
    private var menuBarLabelView: some View {
        let sysEnabled = !registry.preferences.disabledModuleIDs.contains(systemMonitor.descriptor.id)
        let colabEnabled = !registry.preferences.disabledModuleIDs.contains(colabModule.descriptor.id)
        let colabCount = colabEnabled ? colabModule.store.sessions.count : 0
        let colabWarn = colabEnabled && (colabModule.store.guardStatus.isAlert || colabModule.store.lastError != nil)

        if sysEnabled && systemMonitor.store.settings.showInMenuBar {
            SystemMonitorMenuBarLabel(
                store: systemMonitor.store,
                colabActiveCount: colabCount,
                colabWarning: colabWarn
            )
        } else {
            let summary = registry.menuBarSummary
            HStack(spacing: 4) {
                Image(systemName: summary.systemImage)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(summary.hasWarning ? Color.orange : Color.primary)
                Text(summary.text)
                    .monospacedDigit()
            }
        }
    }

    private func bindDelegate() {
        appDelegate.registry = registry
        appDelegate.openMainWindowAction = { [self] in
            openMainAndActivate()
        }
    }

    @ViewBuilder
    private var popoverContainer: some View {
        VStack(spacing: 0) {
            if registry.enabledModules.count > 1 {
                HStack(spacing: 6) {
                    ForEach(registry.enabledModules, id: \.descriptor.id) { module in
                        let isSelected = registry.activeModule?.descriptor.id == module.descriptor.id
                        Button {
                            registry.selectedModuleID = module.descriptor.id
                        } label: {
                            Label(module.descriptor.title, systemImage: module.descriptor.systemImage)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                Divider().padding(.top, 8)
            }

            if let active = registry.activeModule {
                active.makePopoverView {
                    openMainAndActivate()
                }
            } else {
                VStack(spacing: 8) {
                    Text("没有已启用的模块")
                        .font(.subheadline)
                    Button("打开设置") {
                        openMainAndActivate()
                    }
                }
                .padding(16)
                .frame(width: 260)
            }

            Divider()

            HStack {
                Button {
                    openMainAndActivate()
                } label: {
                    Label("打开 MacToolbox", systemImage: "macwindow")
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .foregroundStyle(.secondary)

                Spacer()

                Button("退出") {
                    registry.stopAll()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .onAppear {
            bindDelegate()
        }
    }

    private func openMainAndActivate() {
        registry.applyActivationPolicy(forceRegular: true)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
