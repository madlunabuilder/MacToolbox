import AppKit
import Foundation
import Observation

/// 底座核心注册表：管理所有挂载的小组件模块、全局偏好、代理设置与生命周期。
@MainActor
@Observable
public final class ModuleRegistry {
    public private(set) var modules: [any ToolboxModule] = []
    public var selectedModuleID: String?
    public var preferences: ToolboxPreferences

    public let preferencesStore: ToolboxPreferencesStore
    public let processHost: ProcessHost
    public let notifications: NotificationService
    public let terminal: TerminalLauncher

    public init(
        preferencesStore: ToolboxPreferencesStore = ToolboxPreferencesStore(),
        notifications: NotificationService = NotificationService()
    ) {
        self.preferencesStore = preferencesStore
        self.preferences = preferencesStore.load()
        self.processHost = ProcessHost(preferencesStore: preferencesStore)
        self.notifications = notifications
        self.terminal = TerminalLauncher(preferencesStore: preferencesStore)
    }

    public var enabledModules: [any ToolboxModule] {
        modules.filter { !preferences.disabledModuleIDs.contains($0.descriptor.id) }
    }

    public var activeModule: (any ToolboxModule)? {
        if let selectedModuleID,
           let matched = enabledModules.first(where: { $0.descriptor.id == selectedModuleID }) {
            return matched
        }
        return enabledModules.first
    }

    public func register(_ module: any ToolboxModule) {
        guard !modules.contains(where: { $0.descriptor.id == module.descriptor.id }) else { return }
        modules.append(module)
        if selectedModuleID == nil {
            selectedModuleID = module.descriptor.id
        }
        if !preferences.disabledModuleIDs.contains(module.descriptor.id) {
            module.start()
        }
    }

    public func setModuleEnabled(_ id: String, enabled: Bool) {
        guard let module = modules.first(where: { $0.descriptor.id == id }) else { return }
        if enabled {
            if preferences.disabledModuleIDs.remove(id) != nil {
                savePreferences()
                module.start()
            }
        } else {
            if preferences.disabledModuleIDs.insert(id).inserted {
                savePreferences()
                module.stop()
                if selectedModuleID == id {
                    selectedModuleID = enabledModules.first?.descriptor.id
                }
            }
        }
    }

    public func updateProxy(_ proxy: ProxyConfiguration) {
        preferences.proxy = proxy
        savePreferences()
    }

    public func updateShowDockIcon(_ show: Bool) {
        preferences.showDockIcon = show
        savePreferences()
        applyActivationPolicy()
    }

    public func applyActivationPolicy(forceRegular: Bool = false) {
        let policy: NSApplication.ActivationPolicy = (forceRegular || preferences.showDockIcon) ? .regular : .accessory
        NSApp.setActivationPolicy(policy)
    }

    public func stopAll() {
        for module in modules {
            module.stop()
        }
    }

    /// 聚合当前菜单栏显示摘要：优先显示有告警的模块，否则取当前选中模块。
    public var menuBarSummary: MenuBarSummary {
        if let warningModule = enabledModules.first(where: { $0.menuBarSummary.hasWarning }) {
            return warningModule.menuBarSummary
        }
        if let current = activeModule {
            return current.menuBarSummary
        }
        return MenuBarSummary(text: "Toolbox", systemImage: "wrench.and.screwdriver")
    }

    private func savePreferences() {
        preferencesStore.save(preferences)
    }
}
