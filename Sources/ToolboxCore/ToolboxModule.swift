import Foundation
import SwiftUI

/// 模块静态描述信息。
public struct ModuleDescriptor: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String

    public init(id: String, title: String, subtitle: String, systemImage: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
    }
}

/// 模块向菜单栏提供的轻量摘要信息。
public struct MenuBarSummary: Sendable, Equatable {
    public let text: String
    public let systemImage: String
    public let hasWarning: Bool

    public init(text: String, systemImage: String, hasWarning: Bool = false) {
        self.text = text
        self.systemImage = systemImage
        self.hasWarning = hasWarning
    }
}

/// 所有挂载到 MacToolbox 底座的"小组件模块"统一实现的协议。
/// 后续新增任何小工具（如网络监控、剪贴板、其他云平台管理）只需实现该协议并注册。
@MainActor
public protocol ToolboxModule: AnyObject {
    var descriptor: ModuleDescriptor { get }
    var menuBarSummary: MenuBarSummary { get }

    /// 当模块启用且应用启动时调用（未启用模块不会被调用，保证零开销）。
    func start()
    /// 应用退出或模块停用时调用，用于清理后台轮询与子进程。
    func stop()

    /// 菜单栏 Popover 内的紧凑视图。
    func makePopoverView(openMainWindow: @escaping @MainActor () -> Void) -> AnyView
    /// 主窗口右侧详情视图。
    func makeMainView() -> AnyView
    /// 可选：提供自定义的顶部菜单栏 Label 视图（例如系统监控的双行 Retina 仪表）。
    func makeMenuBarLabel() -> AnyView?
}

public extension ToolboxModule {
    func makeMenuBarLabel() -> AnyView? { nil }
}
