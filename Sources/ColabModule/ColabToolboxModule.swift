import SwiftUI
import ColabCore
import ToolboxCore

/// 将 Colab 管理能力封装为标准的 MacToolbox 可插拔模块。
@MainActor
public final class ColabToolboxModule: ToolboxModule {
    public let descriptor = ModuleDescriptor(
        id: "colab",
        title: "Colab 管理",
        subtitle: "GPU 会话与费用守护",
        systemImage: "bolt.fill"
    )

    public let store: ColabStore
    public let minerUAutomation: MinerUAutomationController

    public init(
        processHost: ProcessHost,
        notifications: NotificationService,
        terminal: TerminalLauncher
    ) {
        let store = ColabStore(
            processHost: processHost,
            notifications: notifications,
            terminal: terminal
        )
        self.store = store
        self.minerUAutomation = MinerUAutomationController(
            processHost: processHost,
            terminal: terminal,
            notifications: notifications,
            colabStore: store
        )
    }

    public var menuBarSummary: MenuBarSummary {
        let count = store.sessions.count
        let hasWarning = store.guardStatus.isAlert || store.lastError != nil

        if count > 0 {
            if let balance = store.usage.balance {
                return MenuBarSummary(
                    text: "\(count) · \(ColabFormatters.cu(balance))",
                    systemImage: hasWarning ? "bolt.trianglebadge.exclamationmark.fill" : "bolt.fill",
                    hasWarning: hasWarning
                )
            }
            return MenuBarSummary(
                text: "\(count) · 未知",
                systemImage: "bolt.trianglebadge.exclamationmark.fill",
                hasWarning: true
            )
        }

        if let balance = store.usage.balance {
            return MenuBarSummary(
                text: "\(ColabFormatters.cu(balance)) CU",
                systemImage: "bolt",
                hasWarning: hasWarning
            )
        }

        return MenuBarSummary(
            text: "Colab",
            systemImage: hasWarning ? "bolt.slash" : "bolt",
            hasWarning: hasWarning
        )
    }

    public func start() {
        store.start()
    }

    public func stop() {
        store.stop()
    }

    public func makePopoverView(openMainWindow: @escaping @MainActor () -> Void) -> AnyView {
        AnyView(ColabPopoverView(store: store, openMainWindow: openMainWindow))
    }

    public func makeMainView() -> AnyView {
        AnyView(ColabMainView(store: store, minerUAutomation: minerUAutomation))
    }
}
