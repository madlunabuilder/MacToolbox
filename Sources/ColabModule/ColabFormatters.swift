import Foundation
import SwiftUI
import ColabCore

enum ColabFormatters {
    static func cu(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    static func cuDetailed(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    static func rate(_ value: Double?) -> String {
        guard let value else { return "未知" }
        return String(format: "%.2f/h", value)
    }

    static func remainingHours(_ hours: Double?) -> String {
        guard let hours else { return "—" }
        if hours >= 100 {
            return ">99h"
        }
        let totalMinutes = Int((hours * 60).rounded())
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }

    static func relativeUpdate(_ date: Date?) -> String {
        guard let date else { return "未刷新" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return m > 0 ? "\(h) 小时 \(m) 分" : "\(h) 小时"
        }
        if m > 0 {
            return s > 0 ? "\(m) 分 \(s) 秒" : "\(m) 分钟"
        }
        return "\(s) 秒"
    }

    static func timeRange(start: Date, end: Date) -> String {
        let cal = Calendar.current
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"
        let startTime = timeFmt.string(from: start)
        let endTime = timeFmt.string(from: end)

        if cal.isDateInToday(start) {
            return "今天 \(startTime) – \(endTime)"
        }
        if cal.isDateInYesterday(start) {
            return "昨天 \(startTime) – \(endTime)"
        }
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "MM/dd"
        return "\(dateFmt.string(from: start)) \(startTime) – \(endTime)"
    }

    static func defaultSessionName(for accelerator: AcceleratorType) -> String {
        let prefix = acceleratorPrefix(for: accelerator)
        let suffix = String(Int(Date().timeIntervalSince1970) % 10000)
        return "colab-\(prefix)-\(suffix)"
    }

    static func acceleratorPrefix(for accelerator: AcceleratorType) -> String {
        accelerator.rawValue.lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// 切换硬件规格时，如果当前名称为空或仍采用 `colab-<硬件>-<后缀>` 格式，则自动同步硬件前缀，
    /// 保留用户修改过的后缀；如果用户完全起了自定义名字，则保持不变。
    static func syncedSessionName(_ currentName: String, for newAccelerator: AcceleratorType) -> String {
        let trimmed = currentName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return defaultSessionName(for: newAccelerator)
        }
        let newPrefix = "colab-\(acceleratorPrefix(for: newAccelerator))-"
        for accel in AcceleratorType.allCases {
            let oldPrefix = "colab-\(acceleratorPrefix(for: accel))-"
            if trimmed.lowercased().hasPrefix(oldPrefix) {
                let suffix = String(trimmed.dropFirst(oldPrefix.count))
                return suffix.isEmpty ? defaultSessionName(for: newAccelerator) : newPrefix + suffix
            }
        }
        return currentName
    }

    static func icon(for accelerator: AcceleratorType) -> String {
        switch accelerator {
        case .cpu:
            return "cpu"
        case .t4, .l4:
            return "memorychip"
        case .a100, .h100:
            return "memorychip.fill"
        case .tpuV5e1, .tpuV6e1:
            return "square.stack.3d.up.fill"
        }
    }

    static func tint(for accelerator: AcceleratorType) -> Color {
        switch accelerator {
        case .cpu:
            return .gray
        case .t4, .l4:
            return .green
        case .a100, .h100:
            return .purple
        case .tpuV5e1, .tpuV6e1:
            return .blue
        }
    }
}
