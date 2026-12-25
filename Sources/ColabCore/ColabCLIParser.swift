import Foundation

/// 解析 google-colab-cli (`colab` v0.8+) 的输出，兼容官方文本格式与 JSON 格式。
public enum ColabCLIParser {
    /// 校验会话名，避免特殊字符引发 CLI 参数歧义。
    public static func isValidSessionName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return false }
        return trimmed.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
        }
    }

    /// 从 `colab whoami` 输出提取邮箱（若无法识别返回 nil，不泄露任何 token）。
    /// 官方输出示例：
    /// ```
    /// Auth provider: oauth2
    /// Email:         user@gmail.com
    /// Audience:      ...
    /// Expires in:    59m
    /// ```
    public static func parseAccountEmail(from text: String) -> String? {
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["email", "account", "user", "sub_email"] {
                if let val = obj[key] as? String, val.contains("@") {
                    return val.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        let pattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range, in: text) {
            return String(text[range])
        }
        return nil
    }

    /// 解析 `colab usage` 输出。若解析失败返回 `.unknown`，绝不返回 0。
    /// 官方输出示例：
    /// ```
    /// Current balance: 84.50 compute units
    /// Usage rate: 1.96/hr
    /// Active assignments: 1
    /// ```
    public static func parseUsage(from text: String, now: Date = Date()) -> UsageSnapshot {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unknown(reason: "colab usage 返回为空")
        }

        // 1. JSON 格式
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let balanceKeys = ["balance", "compute_units", "computeUnits", "remaining", "paidComputeUnitsBalance"]
            let rateKeys = ["burn_rate", "burnRate", "usage_rate", "rate", "consumptionRateHourly"]

            let balance = balanceKeys.compactMap { extractDouble(obj[$0]) }.first
            let rate = rateKeys.compactMap { extractDouble(obj[$0]) }.first

            if let balance {
                return .known(balance: balance, burnRatePerHour: rate, updatedAt: now)
            }
        }

        // 2. 官方文本格式与通用回退
        let balancePatterns = [
            #"(?i)(?:current\s*balance|balance|remaining|available)\s*[:=]\s*([0-9]+(?:\.[0-9]+)?)"#,
            #"(?i)([0-9]+(?:\.[0-9]+)?)\s*(?:cu|compute\s*units?)\b"#
        ]
        let ratePatterns = [
            #"(?i)(?:usage\s*rate|burn\s*rate|consumption\s*rate|rate)\s*[:=]\s*([0-9]+(?:\.[0-9]+)?)"#,
            #"(?i)([0-9]+(?:\.[0-9]+)?)\s*(?:cu)?\s*/\s*(?:h|hr|hour)\b"#
        ]

        let balance = firstMatchedDouble(in: trimmed, patterns: balancePatterns)
        let rate = firstMatchedDouble(in: trimmed, patterns: ratePatterns)

        if let balance {
            return .known(balance: balance, burnRatePerHour: rate, updatedAt: now)
        }

        return .unknown(reason: "无法解析 colab usage 输出格式")
    }

    /// 解析 `colab sessions` 输出。
    /// 官方输出示例：
    /// - 空状态：`[colab] No active sessions found on server.`
    /// - 会话行：`[my-exp] m-s-abc123 | Hardware: A100 | Shape: HIGH_RAM | Variant: GPU`
    /// - 外部会话：`[?] m-s-xyz789 | Hardware: T4 | Shape: STANDARD | Variant: GPU`
    public static func parseSessions(
        from text: String,
        managedMetadata: [String: ManagedSessionRecord],
        now: Date = Date()
    ) -> [ColabRuntime] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 1. 尝试 JSON 格式
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            let items: [[String: Any]]
            if let arr = json as? [[String: Any]] {
                items = arr
            } else if let dict = json as? [String: Any],
                      let arr = dict["sessions"] as? [[String: Any]] {
                items = arr
            } else {
                items = []
            }

            if !items.isEmpty {
                return items.compactMap { item -> ColabRuntime? in
                    let name = (item["name"] as? String)
                        ?? (item["session"] as? String)
                        ?? (item["id"] as? String)
                        ?? ""
                    guard !name.isEmpty else { return nil }

                    let accelRaw = (item["accelerator"] as? String)
                        ?? (item["gpu"] as? String)
                        ?? (item["hardware"] as? String)
                        ?? "CPU"
                    let accel = AcceleratorType.parse(from: accelRaw)
                    let highRAM = (item["high_ram"] as? Bool) ?? (item["highMem"] as? Bool) ?? false
                    let region = (item["region"] as? String) ?? (item["location"] as? String)
                    let id = (item["id"] as? String) ?? (item["endpoint"] as? String) ?? name

                    let meta = managedMetadata[name]
                    let startedAt = meta?.startedAt ?? now
                    let burnRate = extractDouble(item["burn_rate"]) ?? accel.referenceBurnRatePerHour
                    let elapsedHours = max(0, now.timeIntervalSince(startedAt) / 3600.0)
                    let spent = extractDouble(item["spent"]) ?? (elapsedHours * burnRate)

                    return ColabRuntime(
                        id: id,
                        name: name,
                        accelerator: accel,
                        highRAM: meta?.highRAM ?? highRAM,
                        region: region,
                        startedAt: startedAt,
                        autoStopAt: meta?.autoStopAt,
                        estimatedBurnRatePerHour: burnRate,
                        estimatedSpent: spent,
                        managedByApp: meta != nil,
                        watchdogActive: meta?.watchdogActive ?? false
                    )
                }
            }
        }

        // 2. 官方空状态及非会话提示
        let lower = trimmed.lowercased()
        if lower.contains("no active sessions") || lower.contains("no sessions") || lower.contains("none running") {
            return []
        }

        var runtimes: [ColabRuntime] = []
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 匹配官方格式：`[name] endpoint | Hardware: X | Shape: Y | Variant: Z`
        let officialPattern = #"^\[([^\]]+)\]\s+(\S+)(?:\s*\|\s*(.*))?$"#
        let officialRegex = try? NSRegularExpression(pattern: officialPattern)

        for line in lines {
            // 忽略 CLI 状态日志、更新横幅、分隔线、表头
            if line.hasPrefix("[colab]") || line.hasPrefix("Warning:") || line.hasPrefix("To authorize") {
                continue
            }
            if line.hasPrefix("-") || line.hasPrefix("=") || line.hasPrefix("─") { continue }
            let lowerLine = line.lowercased()
            if (lowerLine.contains("session") || lowerLine.contains("name")) &&
               (lowerLine.contains("gpu") || lowerLine.contains("hardware") || lowerLine.contains("status") || lowerLine.contains("accelerator")) {
                continue
            }

            // 优先匹配官方 `[name] endpoint | Hardware: ...` 行
            if let regex = officialRegex,
               let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               match.numberOfRanges >= 3,
               let bracketRange = Range(match.range(at: 1), in: line),
               let endpointRange = Range(match.range(at: 2), in: line) {
                let rawName = String(line[bracketRange]).trimmingCharacters(in: .whitespaces)
                let endpoint = String(line[endpointRange]).trimmingCharacters(in: .whitespaces)
                let isExternal = (rawName == "?")
                let displayName = isExternal ? endpoint : rawName

                let rest = (match.numberOfRanges >= 4 && match.range(at: 3).location != NSNotFound)
                    ? String(line[Range(match.range(at: 3), in: line)!])
                    : ""
                let hardwareField = extractLabeledField("Hardware", from: rest) ?? rest
                let shapeField = extractLabeledField("Shape", from: rest) ?? rest

                let accel = AcceleratorType.parse(from: hardwareField)
                let highRAM = shapeField.uppercased().contains("HIGH")
                let region = extractRegion(from: rest)

                let meta = isExternal ? nil : managedMetadata[displayName]
                let startedAt = meta?.startedAt ?? now
                let burnRate = accel.referenceBurnRatePerHour
                let elapsedHours = max(0, now.timeIntervalSince(startedAt) / 3600.0)

                runtimes.append(
                    ColabRuntime(
                        id: endpoint,
                        name: displayName,
                        accelerator: accel,
                        highRAM: meta?.highRAM ?? highRAM,
                        region: region,
                        startedAt: startedAt,
                        autoStopAt: meta?.autoStopAt,
                        estimatedBurnRatePerHour: burnRate,
                        estimatedSpent: elapsedHours * burnRate,
                        managedByApp: meta != nil,
                        watchdogActive: meta?.watchdogActive ?? false
                    )
                )
                continue
            }

            // 兼容简化表格行（如单元测试 Fake CLI 输出 `train-1 A100 us-central1`）
            let columns = line
                .replacingOccurrences(of: "|", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
            guard columns.count >= 2 else { continue }
            let candidateName = columns[0]
            guard isValidSessionName(candidateName) else { continue }

            let accel = AcceleratorType.parse(from: line)
            let highRAM = lowerLine.contains("high-ram") || lowerLine.contains("high_ram") || lowerLine.contains("highmem")
            let region = extractRegion(from: line)
            let meta = managedMetadata[candidateName]
            let startedAt = meta?.startedAt ?? now
            let burnRate = accel.referenceBurnRatePerHour
            let elapsedHours = max(0, now.timeIntervalSince(startedAt) / 3600.0)

            runtimes.append(
                ColabRuntime(
                    id: "\(candidateName)-\(region ?? "colab")",
                    name: candidateName,
                    accelerator: accel,
                    highRAM: meta?.highRAM ?? highRAM,
                    region: region,
                    startedAt: startedAt,
                    autoStopAt: meta?.autoStopAt,
                    estimatedBurnRatePerHour: burnRate,
                    estimatedSpent: elapsedHours * burnRate,
                    managedByApp: meta != nil,
                    watchdogActive: meta?.watchdogActive ?? false
                )
            )
        }

        return runtimes
    }

    private static func extractLabeledField(_ label: String, from text: String) -> String? {
        let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: label) + #"\s*:\s*([^|]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractDouble(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func firstMatchedDouble(in text: String, patterns: [String]) -> Double? {
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges >= 2,
               let valueRange = Range(match.range(at: 1), in: text),
               let value = Double(text[valueRange]) {
                return value
            }
        }
        return nil
    }

    private static func extractRegion(from text: String) -> String? {
        let pattern = #"\b(?:us|europe|asia|southamerica|northamerica|australia)-[a-z]+[0-9]\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return String(text[range])
    }
}

/// 本应用创建的会话的本地元数据记录（用于追踪启动时间、自动停止目标与 watchdog 状态）。
public struct ManagedSessionRecord: Codable, Sendable, Equatable {
    public let name: String
    public let accelerator: AcceleratorType
    public let highRAM: Bool
    public let startedAt: Date
    public var autoStopAt: Date?
    public var watchdogActive: Bool

    public init(
        name: String,
        accelerator: AcceleratorType,
        highRAM: Bool,
        startedAt: Date = Date(),
        autoStopAt: Date? = nil,
        watchdogActive: Bool = false
    ) {
        self.name = name
        self.accelerator = accelerator
        self.highRAM = highRAM
        self.startedAt = startedAt
        self.autoStopAt = autoStopAt
        self.watchdogActive = watchdogActive
    }
}
