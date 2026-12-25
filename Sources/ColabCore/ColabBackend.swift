import Foundation

/// Colab 后端统一抽象。
public protocol ColabBackend: Sendable {
    func hasLocalOAuthCredential() async -> Bool
    func checkEnvironment() async -> EnvironmentReport
    func fetchSessions() async throws -> [ColabRuntime]
    func fetchUsage() async -> UsageSnapshot
    func startSession(_ request: StartSessionRequest) async throws -> ColabRuntime
    func stopSession(name: String) async throws
    func extendAutoStop(sessionName: String, additionalMinutes: Int) async throws -> Date
    func fetchSessionURL(name: String) async throws -> URL
}

/// Colab 设置文件存储（~/Library/Application Support/MacToolbox/colab-settings.json）。
public final class ColabSettingsStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: ColabSettings

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("colab-settings.json", isDirectory: false)
        self.cached = Self.readFromDisk(url: self.fileURL) ?? ColabSettings()
    }

    public func load() -> ColabSettings {
        lock.withLock { cached }
    }

    public func save(_ settings: ColabSettings) {
        lock.withLock { cached = settings }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Keep silent failure non-fatal; caller retains in-memory copy.
        }
    }

    private static func readFromDisk(url: URL) -> ColabSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ColabSettings.self, from: data)
    }
}
