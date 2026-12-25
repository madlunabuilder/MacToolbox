import AppKit
import SwiftUI
import SystemMonitorCore

/// 用 CoreGraphics 实时绘制 2x Retina 双行紧凑菜单栏仪表图像（类似 iStat Menus / 原生系统仪表美学）。
/// 每个指标左侧配一条 2.5pt 语义水位柱，右侧上行小标签 + 下行等宽数值，极省顶部菜单栏宽度。
@MainActor
public enum MenuBarMetricsRenderer {
    private struct Slot {
        let label: String
        let value: String
        let fillRatio: Double
        let barColor: NSColor
        let width: CGFloat
    }

    public static func renderCompactImage(
        snapshot: SystemMetricsSnapshot,
        settings: SystemMonitorSettings,
        colabActiveCount: Int = 0,
        colabWarning: Bool = false
    ) -> NSImage {
        var slots: [Slot] = []

        if settings.showCPU {
            let ratio = snapshot.cpu.totalUsage
            slots.append(
                Slot(
                    label: "CPU",
                    value: SystemMonitorFormatters.percent(ratio),
                    fillRatio: ratio,
                    barColor: SystemMonitorFormatters.cpuNSColor(ratio),
                    width: 34
                )
            )
        }

        if settings.showMemory {
            let ratio = snapshot.memory.usedRatio
            slots.append(
                Slot(
                    label: "MEM",
                    value: SystemMonitorFormatters.percent(ratio),
                    fillRatio: ratio,
                    barColor: SystemMonitorFormatters.memoryNSColor(snapshot.memory.pressure, ratio: ratio),
                    width: 34
                )
            )
        }

        if settings.showTemperature {
            let temp = snapshot.thermal.primaryCelsius
            let normalized = temp.map { min(1.0, max(0.08, ($0 - 25.0) / 75.0)) } ?? 0.2
            slots.append(
                Slot(
                    label: "TMP",
                    value: SystemMonitorFormatters.celsiusShort(temp),
                    fillRatio: normalized,
                    barColor: SystemMonitorFormatters.tempNSColor(temp),
                    width: 32
                )
            )
        }

        if settings.showNetwork {
            let down = snapshot.network.downloadBytesPerSec
            let up = snapshot.network.uploadBytesPerSec
            let peak = max(down, up)
            let normalized = min(1.0, max(0.08, log10(max(1.0, peak / 1024.0)) / 4.5))
            slots.append(
                Slot(
                    label: "↑" + SystemMonitorFormatters.speedCompact(up),
                    value: "↓" + SystemMonitorFormatters.speedCompact(down),
                    fillRatio: normalized,
                    barColor: .systemBlue,
                    width: 48
                )
            )
        }

        let showColabChip = colabActiveCount > 0 || colabWarning
        let colabChipWidth: CGFloat = showColabChip ? 24 : 0
        let gap: CGFloat = 7
        let totalSlotsWidth = slots.reduce(0) { $0 + $1.width } + CGFloat(max(0, slots.count - 1)) * gap
        let extraGap: CGFloat = (!slots.isEmpty && showColabChip) ? 7 : 0
        let totalWidth = max(24, totalSlotsWidth + extraGap + colabChipWidth + 4)
        let height: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            let labelFont = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
            let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .bold)

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: labelFont,
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.68)
            ]
            let valueAttrs: [NSAttributedString.Key: Any] = [
                .font: valueFont,
                .foregroundColor: NSColor.labelColor
            ]

            var x: CGFloat = 2
            for slot in slots {
                // 左侧 2.5pt 宽实时水位微型柱条
                let trackRect = NSRect(x: x, y: 3.5, width: 2.8, height: 15.0)
                let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 1.4, yRadius: 1.4)
                NSColor.labelColor.withAlphaComponent(0.16).setFill()
                trackPath.fill()

                let clamped = CGFloat(min(1.0, max(0.10, slot.fillRatio)))
                let fillHeight = trackRect.height * clamped
                let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: trackRect.width, height: fillHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.4, yRadius: 1.4)
                slot.barColor.setFill()
                fillPath.fill()

                // 右侧双行文字（上：标签，下：等宽数值）
                let textX = x + 5.0
                (slot.label as NSString).draw(at: NSPoint(x: textX, y: 11.2), withAttributes: labelAttrs)
                (slot.value as NSString).draw(at: NSPoint(x: textX, y: 1.4), withAttributes: valueAttrs)

                x += slot.width + gap
            }

            if showColabChip {
                let chipX = slots.isEmpty ? 2 : (x - gap + extraGap)
                let pillRect = NSRect(x: chipX, y: 4.0, width: 22, height: 14)
                let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 7, yRadius: 7)
                (colabWarning ? NSColor.systemOrange : NSColor.systemOrange.withAlphaComponent(0.22)).setFill()
                pillPath.fill()

                let badgeText = colabActiveCount > 0 ? "⚡\(colabActiveCount)" : "⚡"
                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold),
                    .foregroundColor: colabWarning ? NSColor.white : NSColor.systemOrange
                ]
                let textSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
                let tx = pillRect.midX - textSize.width / 2
                let ty = pillRect.midY - textSize.height / 2
                (badgeText as NSString).draw(at: NSPoint(x: tx, y: ty), withAttributes: badgeAttrs)
            }

            return true
        }
        image.isTemplate = false
        return image
    }
}

/// 顶部状态栏视图：支持「双行紧凑 Retina 仪表」与「单行原生文字」双样式。
public struct SystemMonitorMenuBarLabel: View {
    @Bindable var store: SystemMonitorStore
    public let colabActiveCount: Int
    public let colabWarning: Bool

    public init(store: SystemMonitorStore, colabActiveCount: Int = 0, colabWarning: Bool = false) {
        self.store = store
        self.colabActiveCount = colabActiveCount
        self.colabWarning = colabWarning
    }

    public var body: some View {
        let s = store.settings
        let hasAnyMetric = s.showCPU || s.showMemory || s.showTemperature || s.showNetwork

        if !s.showInMenuBar || !hasAnyMetric {
            HStack(spacing: 4) {
                Image(systemName: colabWarning ? "bolt.trianglebadge.exclamationmark.fill" : "wrench.and.screwdriver")
                if colabActiveCount > 0 {
                    Text("\(colabActiveCount)")
                        .monospacedDigit()
                }
            }
        } else if s.menuBarStyle == .compactTwoLine {
            Image(
                nsImage: MenuBarMetricsRenderer.renderCompactImage(
                    snapshot: store.snapshot,
                    settings: s,
                    colabActiveCount: colabActiveCount,
                    colabWarning: colabWarning
                )
            )
        } else {
            HStack(spacing: 7) {
                if s.showCPU {
                    Text("CPU \(SystemMonitorFormatters.percent(store.snapshot.cpu.totalUsage))")
                }
                if s.showMemory {
                    Text("MEM \(SystemMonitorFormatters.percent(store.snapshot.memory.usedRatio))")
                }
                if s.showTemperature {
                    Text(SystemMonitorFormatters.celsius(store.snapshot.thermal.primaryCelsius))
                }
                if s.showNetwork {
                    Text("↑\(SystemMonitorFormatters.speedCompact(store.snapshot.network.uploadBytesPerSec)) ↓\(SystemMonitorFormatters.speedCompact(store.snapshot.network.downloadBytesPerSec))")
                }
                if colabActiveCount > 0 || colabWarning {
                    Text(colabActiveCount > 0 ? "⚡\(colabActiveCount)" : "⚡")
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .monospacedDigit()
        }
    }
}
