import Foundation

/// 全局网络代理配置，用于透传给所有 CLI 子进程（如 colab）。
public struct ProxyConfiguration: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var httpProxy: String
    public var httpsProxy: String
    public var noProxy: String

    public init(
        enabled: Bool = false,
        httpProxy: String = "http://127.0.0.1:7890",
        httpsProxy: String = "http://127.0.0.1:7890",
        noProxy: String = "localhost,127.0.0.1"
    ) {
        self.enabled = enabled
        self.httpProxy = httpProxy
        self.httpsProxy = httpsProxy
        self.noProxy = noProxy
    }

    public func environmentOverlay() -> [String: String] {
        guard enabled else { return [:] }
        var env: [String: String] = [:]
        let trimmedHTTP = httpProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHTTPS = httpsProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNoProxy = noProxy.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmedHTTP.isEmpty {
            env["HTTP_PROXY"] = trimmedHTTP
            env["http_proxy"] = trimmedHTTP
        }
        if !trimmedHTTPS.isEmpty {
            env["HTTPS_PROXY"] = trimmedHTTPS
            env["https_proxy"] = trimmedHTTPS
        } else if !trimmedHTTP.isEmpty {
            env["HTTPS_PROXY"] = trimmedHTTP
            env["https_proxy"] = trimmedHTTP
        }
        if !trimmedNoProxy.isEmpty {
            env["NO_PROXY"] = trimmedNoProxy
            env["no_proxy"] = trimmedNoProxy
        }
        return env
    }
}

/// 底座级全局偏好配置（不存放任何敏感凭据或 OAuth Token）。
public struct ToolboxPreferences: Codable, Sendable, Equatable {
    public var showDockIcon: Bool
    public var launchAtLoginHintDismissed: Bool
    public var proxy: ProxyConfiguration
    public var disabledModuleIDs: Set<String>

    public init(
        showDockIcon: Bool = false,
        launchAtLoginHintDismissed: Bool = false,
        proxy: ProxyConfiguration = ProxyConfiguration(),
        disabledModuleIDs: Set<String> = []
    ) {
        self.showDockIcon = showDockIcon
        self.launchAtLoginHintDismissed = launchAtLoginHintDismissed
        self.proxy = proxy
        self.disabledModuleIDs = disabledModuleIDs
    }
}

/// 轻量 JSON 配置持久化（存放在 ~/Library/Application Support/MacToolbox/）。
public final class ToolboxPreferencesStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: ToolboxPreferences

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("preferences.json", isDirectory: false)
        self.cached = Self.readFromDisk(url: self.fileURL) ?? ToolboxPreferences()
    }

    public func load() -> ToolboxPreferences {
        lock.withLock { cached }
    }

    public func save(_ preferences: ToolboxPreferences) {
        lock.withLock {
            cached = preferences
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(preferences)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLogger.core.error("Failed to persist preferences: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func readFromDisk(url: URL) -> ToolboxPreferences? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ToolboxPreferences.self, from: data)
    }
}
