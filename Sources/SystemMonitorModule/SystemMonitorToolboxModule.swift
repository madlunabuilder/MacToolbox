import SwiftUI
import SystemMonitorCore
import ToolboxCore

/// 将 macOS 原生系统监控封装为 MacToolbox 可插拔模块。
@MainActor
public final class SystemMonitorToolboxModule: ToolboxModule {
    public let descriptor = ModuleDescriptor(
        id: "system-monitor",
        title: "系统监控",
        subtitle: "CPU · 内存 · 网速 · 软件排行",
        systemImage: "gauge.with.dots.needle.67percent"
    )

    public let store: SystemMonitorStore

    public init(processHost: ProcessHost) {
        self.store = SystemMonitorStore(processHost: processHost)
    }

    public var menuBarSummary: MenuBarSummary {
        let cpu = SystemMonitorFormatters.percent(store.snapshot.cpu.totalUsage)
        let mem = SystemMonitorFormatters.percent(store.snapshot.memory.usedRatio)
        let temp = SystemMonitorFormatters.celsiusShort(store.snapshot.thermal.primaryCelsius)
        let isHot = (store.snapshot.thermal.primaryCelsius ?? 0) >= 85 || store.snapshot.memory.pressure == .critical
        return MenuBarSummary(
            text: "\(cpu) · \(mem) · \(temp)",
            systemImage: "gauge.with.dots.needle.67percent",
            hasWarning: isHot
        )
    }

    public func start() {
        store.start()
    }

    public func stop() {
        store.stop()
    }

    public func makePopoverView(openMainWindow: @escaping @MainActor () -> Void) -> AnyView {
        AnyView(SystemMonitorPopoverView(store: store, openMainWindow: openMainWindow))
    }

    public func makeMainView() -> AnyView {
        AnyView(SystemMonitorMainView(store: store))
    }

    public func makeMenuBarLabel() -> AnyView? {
        AnyView(SystemMonitorMenuBarLabel(store: store))
    }
}
