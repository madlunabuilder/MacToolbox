import Foundation
import OSLog

/// 统一日志入口，基于 Apple OSLog，低开销且可被 Console.app 按 subsystem/category 过滤。
public enum AppLogger {
    public static let subsystem = "com.mactoolbox.app"

    public static let core = Logger(subsystem: subsystem, category: "core")
    public static let process = Logger(subsystem: subsystem, category: "process")
    public static let colab = Logger(subsystem: subsystem, category: "colab")
    public static let guardEngine = Logger(subsystem: subsystem, category: "cost-guard")
}
