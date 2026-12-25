import AppKit
import Foundation
import SwiftUI
import SystemMonitorCore

enum SystemMonitorFormatters {
    static func percent(_ ratio: Double) -> String {
        let pct = Int((min(1.0, max(0.0, ratio)) * 100.0).rounded())
        return "\(pct)%"
    }

    static func percentOneDecimal(_ ratio: Double) -> String {
        String(format: "%.1f%%", min(1.0, max(0.0, ratio)) * 100.0)
    }

    static func celsius(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f°C", value)
    }

    static func celsiusShort(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f°", value)
    }

    static func celsiusDetailed(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f °C", value)
    }

    static func bytesGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        }
        if gb >= 10 {
            return String(format: "%.1f GB", gb)
        }
        if gb >= 1 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }

    static func speed(_ bytesPerSec: Double) -> String {
        let val = max(0, bytesPerSec)
        if val >= 1_048_576 {
            return String(format: "%.1f MB/s", val / 1_048_576)
        }
        if val >= 1024 {
            return String(format: "%.0f KB/s", val / 1024)
        }
        return String(format: "%.0f B/s", val)
    }

    static func speedCompact(_ bytesPerSec: Double) -> String {
        let val = max(0, bytesPerSec)
        if val >= 1_048_576 {
            return String(format: "%.1fM", val / 1_048_576)
        }
        if val >= 1024 {
            return String(format: "%.0fK", val / 1024)
        }
        return "0K"
    }

    static func cpuColor(_ ratio: Double) -> Color {
        if ratio >= 0.85 { return .red }
        if ratio >= 0.65 { return .orange }
        return .cyan
    }

    static func cpuNSColor(_ ratio: Double) -> NSColor {
        if ratio >= 0.85 { return .systemRed }
        if ratio >= 0.65 { return .systemOrange }
        return .systemCyan
    }

    static func memoryColor(_ pressure: MemoryPressureLevel, ratio: Double) -> Color {
        switch pressure {
        case .critical: return .red
        case .warning: return .orange
        case .nominal: return ratio >= 0.72 ? .orange : .purple
        }
    }

    static func memoryNSColor(_ pressure: MemoryPressureLevel, ratio: Double) -> NSColor {
        switch pressure {
        case .critical: return .systemRed
        case .warning: return .systemOrange
        case .nominal: return ratio >= 0.72 ? .systemOrange : .systemPurple
        }
    }

    static func tempColor(_ celsius: Double?) -> Color {
        guard let celsius else { return .secondary }
        if celsius >= 85 { return .red }
        if celsius >= 72 { return .orange }
        if celsius >= 55 { return .teal }
        return .green
    }

    static func tempNSColor(_ celsius: Double?) -> NSColor {
        guard let celsius else { return .secondaryLabelColor }
        if celsius >= 85 { return .systemRed }
        if celsius >= 72 { return .systemOrange }
        if celsius >= 55 { return .systemTeal }
        return .systemGreen
    }
}
