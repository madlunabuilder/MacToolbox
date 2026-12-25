import CoreFoundation
import Foundation
import ToolboxCore

/// macOS 隔空投送（AirDrop）接收模式，对应 `com.apple.sharingd` 的 `DiscoverableMode`。
public enum AirDropDiscoverableMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off = "Off"
    case contactsOnly = "Contacts Only"
    case everyone = "Everyone"

    public var id: String { rawValue }

    public var isEnabled: Bool {
        self != .off
    }

    public var displayName: String {
        switch self {
        case .off: return "已关闭"
        case .contactsOnly: return "仅限联系人"
        case .everyone: return "所有人"
        }
    }

    public static func parse(from raw: String?) -> AirDropDiscoverableMode {
        guard let raw else { return .off }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "everyone": return .everyone
        case "contacts only", "contactsonly": return .contactsOnly
        default: return .off
        }
    }
}

/// 隔空投送（AirDrop）状态读写服务：
/// - 读取走原生 CFPreferences（纯内存 < 0.1ms，实时与系统控制中心同步）
/// - 写入统一走 ToolboxCore.ProcessHost（遵循全应用单一子进程规范）
public actor AirDropService {
    private static let domain = "com.apple.sharingd"
    private static let key = "DiscoverableMode"

    private let processHost: ProcessHost

    public init(processHost: ProcessHost) {
        self.processHost = processHost
    }

    /// 轻量只读当前系统的隔空投送状态。
    public nonisolated static func readCurrentMode() -> AirDropDiscoverableMode {
        CFPreferencesAppSynchronize(domain as CFString)
        let raw = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? String
        return AirDropDiscoverableMode.parse(from: raw)
    }

    /// 切换隔空投送模式并轻重启 sharingd 使系统控制中心和无线发现立即生效。
    public func setMode(_ mode: AirDropDiscoverableMode) async throws {
        let writeOut = try await processHost.run(
            executable: "/usr/bin/defaults",
            arguments: ["write", Self.domain, Self.key, "-string", mode.rawValue],
            timeout: .seconds(5)
        )
        guard writeOut.isSuccess else {
            let detail = writeOut.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(
                domain: "AirDropService",
                code: Int(writeOut.exitCode),
                userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "无法写入隔空投送偏好设置" : detail]
            )
        }

        // 通知 launchd 自动重载 sharingd；若 sharingd 当前未运行（exit != 0）忽略即可
        _ = try? await processHost.run(
            executable: "/usr/bin/killall",
            arguments: ["sharingd"],
            timeout: .seconds(5)
        )
    }
}
