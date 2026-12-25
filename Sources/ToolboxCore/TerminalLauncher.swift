import AppKit
import Foundation

/// 终端启动器错误定义。
public enum TerminalLauncherError: Error, LocalizedError, Sendable {
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .writeFailed(let detail):
            return "无法生成终端启动脚本：\(detail)"
        }
    }
}

/// 通过生成 `.command` 脚本并用 NSWorkspace 交给 Terminal.app 打开，
/// 完全不需要 macOS「自动化」权限，同时自动注入增强 PATH 与全局代理环境变量。
@MainActor
public final class TerminalLauncher {
    private let preferencesStore: ToolboxPreferencesStore
    private let scriptsDirectory: URL

    public init(preferencesStore: ToolboxPreferencesStore, scriptsDirectory: URL? = nil) {
        self.preferencesStore = preferencesStore
        if let scriptsDirectory {
            self.scriptsDirectory = scriptsDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.scriptsDirectory = appSupport
                .appendingPathComponent("MacToolbox", isDirectory: true)
                .appendingPathComponent("scripts", isDirectory: true)
        }
    }

    /// 使用单引号安全转义 shell 参数（内部 `'` 替换为 `'\''`）。
    public nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 生成完整的 zsh `.command` 脚本内容。
    public nonisolated static func scriptContents(
        executable: String,
        arguments: [String],
        title: String,
        environment: [String: String],
        path: String
    ) -> String {
        var lines: [String] = [
            "#!/bin/zsh",
            "export PATH=\(shellQuote(path))"
        ]

        for key in environment.keys.sorted() {
            if let value = environment[key] {
                lines.append("export \(key)=\(shellQuote(value))")
            }
        }

        let commandLine = ([executable] + arguments)
            .map { shellQuote($0) }
            .joined(separator: " ")

        lines.append("clear")
        lines.append("printf '%s\\n\\n' \(shellQuote(title))")
        lines.append(commandLine)
        lines.append("code=$?")
        lines.append("echo")
        lines.append("if [ $code -eq 0 ]; then echo \"✅ 已完成，可以关闭此窗口回到 MacToolbox。\"; else echo \"❌ 命令退出码 $code，可回到 MacToolbox 查看或重试。\"; fi")

        return lines.joined(separator: "\n") + "\n"
    }

    /// 在 scripts 目录下写入辅助脚本文件（例如 `colab exec -f` 使用的 `.py` 包装文件），返回本地文件路径。
    public func writePayloadFile(named fileName: String, contents: String) throws -> URL {
        let url = scriptsDirectory.appendingPathComponent(fileName, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch {
            throw TerminalLauncherError.writeFailed(error.localizedDescription)
        }
    }

    /// 写出 `.command` 脚本并在 macOS Terminal.app 中打开运行。
    public func open(
        executable: String,
        arguments: [String],
        title: String,
        scriptName: String = "run"
    ) throws {
        let environment = preferencesStore.load().proxy.environmentOverlay()
        let path = ProcessHost.augmentedSearchPaths().joined(separator: ":")
        let content = Self.scriptContents(
            executable: executable,
            arguments: arguments,
            title: title,
            environment: environment,
            path: path
        )

        let scriptURL = scriptsDirectory.appendingPathComponent("\(scriptName).command", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
            try content.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            throw TerminalLauncherError.writeFailed(error.localizedDescription)
        }

        if let termURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: termURL, configuration: config) { _, error in
                if let error {
                    AppLogger.core.error("Failed to open Terminal script: \(error.localizedDescription, privacy: .public)")
                }
            }
        } else {
            NSWorkspace.shared.open(scriptURL)
        }
    }
}
