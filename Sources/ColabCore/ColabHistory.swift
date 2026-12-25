import Foundation

/// 历史记录来源。
public enum SessionHistorySource: String, Codable, Sendable {
    case app
    case cliLog
}

/// 单次已结束 Colab 会话的使用历史记录。
public struct ColabSessionHistoryEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var sessionName: String
    public var accelerator: AcceleratorType
    public var highRAM: Bool
    public var region: String?
    public var startedAt: Date
    public var endedAt: Date
    public var estimatedSpentCU: Double
    public var endReason: String
    public var mountedDrive: Bool
    public var executionCount: Int
    public var source: SessionHistorySource

    public init(
        id: String,
        sessionName: String,
        accelerator: AcceleratorType,
        highRAM: Bool = false,
        region: String? = nil,
        startedAt: Date,
        endedAt: Date,
        estimatedSpentCU: Double,
        endReason: String,
        mountedDrive: Bool = false,
        executionCount: Int = 0,
        source: SessionHistorySource = .app
    ) {
        self.id = id
        self.sessionName = sessionName
        self.accelerator = accelerator
        self.highRAM = highRAM
        self.region = region
        self.startedAt = startedAt
        self.endedAt = max(startedAt, endedAt)
        self.estimatedSpentCU = max(0, estimatedSpentCU)
        self.endReason = endReason
        self.mountedDrive = mountedDrive
        self.executionCount = executionCount
        self.source = source
    }

    public var durationSeconds: TimeInterval {
        max(0, endedAt.timeIntervalSince(startedAt))
    }

    /// 构造稳定去重键（按会话名 + 启动时间精确到秒），避免同一会话被重复导入。
    public static func stableID(sessionName: String, startedAt: Date) -> String {
        "\(sessionName)-\(Int(startedAt.timeIntervalSince1970))"
    }
}

/// 解析 `~/.config/colab-cli/history/*.jsonl` 中的历史会话记录。
public enum ColabCLIHistoryImporter {
    public static func importFromDirectory(_ directory: URL) -> [ColabSessionHistoryEntry] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [ColabSessionHistoryEntry] = []
        for file in files where file.pathExtension == "jsonl" {
            let sessionName = file.deletingPathExtension().lastPathComponent
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                entries.append(contentsOf: parseJSONL(text, sessionName: sessionName))
            }
        }
        return entries.sorted { $0.endedAt > $1.endedAt }
    }

    public static func parseJSONL(_ text: String, sessionName: String) -> [ColabSessionHistoryEntry] {
        struct OpenSpan {
            var startedAt: Date
            var accelerator: AcceleratorType
            var highRAM: Bool
            var mountedDrive: Bool
            var executionCount: Int
        }

        var results: [ColabSessionHistoryEntry] = []
        var current: OpenSpan?

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eventType = obj["event_type"] as? String,
                  let tsStr = obj["timestamp"] as? String,
                  let ts = parseISO8601(tsStr) else {
                continue
            }

            switch eventType {
            case "session_created":
                let accelRaw = (obj["accelerator"] as? String) ?? "CPU"
                let shapeRaw = (obj["machine_shape"] as? String) ?? ""
                current = OpenSpan(
                    startedAt: ts,
                    accelerator: AcceleratorType.parse(from: accelRaw),
                    highRAM: shapeRaw.uppercased().contains("HIGH"),
                    mountedDrive: false,
                    executionCount: 0
                )
            case "drive_auth_success":
                current?.mountedDrive = true
            case "automation":
                if (obj["op"] as? String) == "drivemount" {
                    current?.mountedDrive = true
                }
            case "execution":
                current?.executionCount += 1
            case "session_terminated":
                guard let span = current else { continue }
                let durationHours = max(0, ts.timeIntervalSince(span.startedAt) / 3600.0)
                let spent = durationHours * span.accelerator.referenceBurnRatePerHour
                let rawReason = (obj["reason"] as? String) ?? ""
                let reason = formatEndReason(rawReason)

                results.append(
                    ColabSessionHistoryEntry(
                        id: ColabSessionHistoryEntry.stableID(sessionName: sessionName, startedAt: span.startedAt),
                        sessionName: sessionName,
                        accelerator: span.accelerator,
                        highRAM: span.highRAM,
                        region: nil,
                        startedAt: span.startedAt,
                        endedAt: ts,
                        estimatedSpentCU: spent,
                        endReason: reason,
                        mountedDrive: span.mountedDrive,
                        executionCount: span.executionCount,
                        source: .cliLog
                    )
                )
                current = nil
            default:
                break
            }
        }

        return results
    }

    private static func formatEndReason(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty || lower == "user_requested" || lower == "manual" || lower == "stopped" {
            return "已停止"
        }
        if lower.contains("timeout") || lower.contains("idle") {
            return "超时自动停止"
        }
        if lower.contains("guard") {
            return "费用守护停止"
        }
        return raw
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: value) {
            return d
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}

/// 使用历史持久化存储（~/Library/Application Support/MacToolbox/colab-history.json），
/// 自动合并 `~/.config/colab-cli/history/*.jsonl` 中的历史记录。
public final class ColabHistoryStore: @unchecked Sendable {
    private static let maxEntries = 200

    private let fileURL: URL
    private let cliHistoryDirectory: URL?
    private let lock = NSLock()
    private var cached: [ColabSessionHistoryEntry]

    public init(directory: URL? = nil, cliHistoryDirectory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("MacToolbox", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("colab-history.json", isDirectory: false)
        if let cliHistoryDirectory {
            self.cliHistoryDirectory = cliHistoryDirectory
        } else if directory == nil {
            self.cliHistoryDirectory = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent(".config/colab-cli/history", isDirectory: true)
        } else {
            self.cliHistoryDirectory = nil
        }

        let diskEntries = Self.readFromDisk(url: self.fileURL)
        self.cached = diskEntries
        _ = self.syncFromCLILogs()
    }

    public func load() -> [ColabSessionHistoryEntry] {
        lock.withLock { cached }
    }

    /// 将单次结束的会话归档写入历史（若已有同 ID 的 CLI 记录则保留更丰富的字段）。
    @discardableResult
    public func record(_ entry: ColabSessionHistoryEntry) -> [ColabSessionHistoryEntry] {
        let updated: [ColabSessionHistoryEntry] = lock.withLock {
            var list = cached
            if let idx = list.firstIndex(where: { Self.isSameSession($0, entry) }) {
                var merged = entry
                merged.mountedDrive = entry.mountedDrive || list[idx].mountedDrive
                merged.executionCount = max(entry.executionCount, list[idx].executionCount)
                list[idx] = merged
            } else {
                list.append(entry)
            }
            list.sort { $0.endedAt > $1.endedAt }
            if list.count > Self.maxEntries {
                list = Array(list.prefix(Self.maxEntries))
            }
            cached = list
            return list
        }
        persist(updated)
        return updated
    }

    /// 扫描 `~/.config/colab-cli/history/*.jsonl` 并增量合并尚未记录的历史。
    @discardableResult
    public func syncFromCLILogs() -> [ColabSessionHistoryEntry] {
        guard let cliDir = cliHistoryDirectory else {
            return load()
        }
        let imported = ColabCLIHistoryImporter.importFromDirectory(cliDir)
        guard !imported.isEmpty else {
            return load()
        }

        var didChange = false
        let updated: [ColabSessionHistoryEntry] = lock.withLock {
            var list = cached
            for item in imported {
                if let idx = list.firstIndex(where: { Self.isSameSession($0, item) }) {
                    // 补充网盘挂载与执行次数等详细信息
                    if item.mountedDrive && !list[idx].mountedDrive {
                        list[idx].mountedDrive = true
                        didChange = true
                    }
                    if item.executionCount > list[idx].executionCount {
                        list[idx].executionCount = item.executionCount
                        didChange = true
                    }
                } else {
                    list.append(item)
                    didChange = true
                }
            }
            if didChange {
                list.sort { $0.endedAt > $1.endedAt }
                if list.count > Self.maxEntries {
                    list = Array(list.prefix(Self.maxEntries))
                }
                cached = list
            }
            return list
        }
        if didChange {
            persist(updated)
        }
        return updated
    }

    public func delete(id: String) -> [ColabSessionHistoryEntry] {
        let updated: [ColabSessionHistoryEntry] = lock.withLock {
            cached.removeAll { $0.id == id }
            return cached
        }
        persist(updated)
        return updated
    }

    public func clearAll() -> [ColabSessionHistoryEntry] {
        lock.withLock { cached = [] }
        persist([])
        return []
    }

    private static func isSameSession(_ a: ColabSessionHistoryEntry, _ b: ColabSessionHistoryEntry) -> Bool {
        if a.id == b.id { return true }
        // 同名会话且启动时间相差在 120 秒以内，视为同一次会话（兼容 App 与 CLI 时间戳略有偏差）
        return a.sessionName == b.sessionName && abs(a.startedAt.timeIntervalSince(b.startedAt)) < 120
    }

    private func persist(_ entries: [ColabSessionHistoryEntry]) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }

    private static func readFromDisk(url: URL) -> [ColabSessionHistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ColabSessionHistoryEntry].self, from: data)) ?? []
    }
}
