import AppKit
import Darwin
import Foundation

public enum ProcessTerminationError: Error, LocalizedError, Sendable {
    case protectedProcess(String)
    case noValidTargets
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .protectedProcess(let name):
            return "「\(name)」属于系统关键进程或 MacToolbox 自身，已受保护不可退出。"
        case .noValidTargets:
            return "该软件已退出或没有可操作的进程。"
        case .failed(let msg):
            return "退出失败：\(msg)"
        }
    }
}

/// 安全的软件/进程退出器：
/// - 保护 macOS 关键系统进程与 MacToolbox 自身，防误杀导致黑屏或注销；
/// - 优先通过 NSRunningApplication.terminate() 优雅退出，允许软件提示保存文档；
/// - 支持用户确认后的强制退出（forceTerminate + SIGKILL）。
@MainActor
public enum ProcessTerminator {
    private static let protectedNames: Set<String> = [
        "mactoolbox",
        "kernel_task",
        "launchd",
        "windowserver",
        "loginwindow",
        "finder",
        "dock",
        "systemuiserver",
        "controlcenter",
        "notificationcenter",
        "coreaudiod",
        "bluetoothd",
        "mds",
        "mds_stores",
        "cfprefsd",
        "distnoted",
        "opendirectoryd",
        "securityd",
        "trustd",
        "usereventagent"
    ]

    public static func isProtected(_ item: AppUsageItem) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if item.pids.contains(selfPID) {
            return true
        }
        return protectedNames.contains(item.name.lowercased())
    }

    public static func terminate(_ item: AppUsageItem, force: Bool) throws {
        guard !isProtected(item) else {
            throw ProcessTerminationError.protectedProcess(item.name)
        }
        guard !item.pids.isEmpty else {
            throw ProcessTerminationError.noValidTargets
        }

        let runningApps = NSWorkspace.shared.runningApplications
        var matchedApps: [NSRunningApplication] = []

        if let bundlePath = item.appBundlePath {
            let targetURL = URL(fileURLWithPath: bundlePath).standardizedFileURL
            matchedApps = runningApps.filter { app in
                app.bundleURL?.standardizedFileURL == targetURL
            }
        }
        if matchedApps.isEmpty {
            let pidSet = Set(item.pids)
            matchedApps = runningApps.filter { pidSet.contains($0.processIdentifier) }
        }

        var didAct = false
        for app in matchedApps where !app.isTerminated {
            let ok = force ? app.forceTerminate() : app.terminate()
            if ok { didAct = true }
        }

        // 对于非 GUI 命令行进程（或强制退出时清理残余 Helper 子进程），直接发送 POSIX 信号
        if matchedApps.isEmpty || force {
            let sig = force ? SIGKILL : SIGTERM
            for pid in item.pids where pid > 1 && pid != ProcessInfo.processInfo.processIdentifier {
                if kill(pid, sig) == 0 {
                    didAct = true
                }
            }
        }

        if !didAct {
            throw ProcessTerminationError.failed("无法向「\(item.name)」发送退出信号（可能权限不足或已退出）")
        }
    }
}
