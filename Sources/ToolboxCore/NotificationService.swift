import Foundation
import UserNotifications

/// 系统通知封装。
/// 注意：在非 .app Bundle（如直接 swift run）下调用 UNUserNotificationCenter.current() 会抛出异常，
/// 因此此处先检测运行环境，确保开发期裸跑与 .app 正式运行均安全无崩溃。
public actor NotificationService {
    private let supportsUserNotifications: Bool
    private var authorizationRequested = false

    public init() {
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        self.supportsUserNotifications = isAppBundle
    }

    public func requestAuthorizationIfNeeded() async {
        guard supportsUserNotifications, !authorizationRequested else { return }
        authorizationRequested = true
        let center = UNUserNotificationCenter.current()
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            AppLogger.core.warning("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func post(title: String, body: String, identifier: String = UUID().uuidString) async {
        AppLogger.core.notice("Notification [\(title, privacy: .public)]: \(body, privacy: .public)")
        guard supportsUserNotifications else { return }

        await requestAuthorizationIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            AppLogger.core.error("Failed to post notification: \(error.localizedDescription, privacy: .public)")
        }
    }
}
