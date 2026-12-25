import AppKit
import SwiftUI
import SystemMonitorCore

/// 轻量应用图标内存缓存，避免每 2 秒刷新排行时重复访问文件系统。
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for appBundlePath: String?) -> NSImage? {
        guard let path = appBundlePath else { return nil }
        if let existing = cache[path] {
            return existing
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 24, height: 24)
        cache[path] = img
        return img
    }
}

/// 单个软件资源占用排行行（原生 App 图标 + 名称 + 进程数 + 占比条 + 精准数值 + 可选退出菜单）。
struct AppUsageRowView: View {
    let item: AppUsageItem
    let valueText: String
    let fillRatio: Double
    let barColor: Color
    let compact: Bool
    let onQuit: (() -> Void)?
    let onRequestForceQuit: (() -> Void)?

    init(
        item: AppUsageItem,
        valueText: String,
        fillRatio: Double,
        barColor: Color,
        compact: Bool = false,
        onQuit: (() -> Void)? = nil,
        onRequestForceQuit: (() -> Void)? = nil
    ) {
        self.item = item
        self.valueText = valueText
        self.fillRatio = min(1.0, max(0.03, fillRatio))
        self.barColor = barColor
        self.compact = compact
        self.onQuit = onQuit
        self.onRequestForceQuit = onRequestForceQuit
    }

    var body: some View {
        let protected = ProcessTerminator.isProtected(item)
        HStack(spacing: compact ? 8 : 10) {
            if let nsIcon = AppIconCache.icon(for: item.appBundlePath) {
                Image(nsImage: nsIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.secondary.opacity(0.16))
                    Image(systemName: "terminal.fill")
                        .font(.system(size: compact ? 9 : 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
            }

            VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                HStack(spacing: 4) {
                    Text(item.name)
                        .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                        .lineLimit(1)
                    if item.processCount > 1 {
                        Text("×\(item.processCount)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(valueText)
                        .font((compact ? Font.caption : Font.callout).weight(.semibold).monospacedDigit())
                        .foregroundStyle(barColor)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Color.primary.opacity(0.07))
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(barColor.gradient)
                            .frame(width: geo.size.width * fillRatio)
                    }
                }
                .frame(height: compact ? 3.5 : 4.5)
            }

            if !protected, (onQuit != nil || onRequestForceQuit != nil) {
                Menu {
                    if let onQuit {
                        Button("退出「\(item.name)」") {
                            onQuit()
                        }
                    }
                    if let onRequestForceQuit {
                        Button("强制退出…", role: .destructive) {
                            onRequestForceQuit()
                        }
                    }
                    if let bundlePath = item.appBundlePath {
                        Divider()
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundlePath)])
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: compact ? 12 : 14))
                        .foregroundStyle(.secondary.opacity(0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("退出或定位此软件")
            }
        }
    }
}

/// 控制中心风格的渐变圆环进度仪表（纯 SwiftUI，零第三方库）。
struct CircularMetricRing: View {
    let title: String
    let valueText: String
    let subtitle: String
    let progress: Double // 0.0 ... 1.0
    let gradientColors: [Color]
    let diameter: CGFloat

    init(
        title: String,
        valueText: String,
        subtitle: String,
        progress: Double,
        gradientColors: [Color],
        diameter: CGFloat = 78
    ) {
        self.title = title
        self.valueText = valueText
        self.subtitle = subtitle
        self.progress = min(1.0, max(0.0, progress))
        self.gradientColors = gradientColors
        self.diameter = diameter
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 7)

                Circle()
                    .trim(from: 0, to: max(0.03, progress))
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: gradientColors),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360)
                        ),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.35), value: progress)

                VStack(spacing: 1) {
                    Text(valueText)
                        .font(.system(size: diameter * 0.23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(title)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: diameter, height: diameter)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 高性能 60 点原生 Canvas 实时面积折线图（极低绘制开销）。
struct LiveSparklineChart: View {
    let values: [Double]
    let minValue: Double
    let maxValue: Double
    let lineColor: Color
    let height: CGFloat

    init(
        values: [Double],
        minValue: Double = 0,
        maxValue: Double = 1,
        lineColor: Color = .cyan,
        height: CGFloat = 56
    ) {
        self.values = values
        self.minValue = minValue
        self.maxValue = maxValue
        self.lineColor = lineColor
        self.height = height
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            guard w > 4, h > 4 else { return }

            // 背景两条柔和参考线
            for frac in [0.25, 0.5, 0.75] {
                var guide = Path()
                let y = h * frac
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: w, y: y))
                ctx.stroke(
                    guide,
                    with: .color(Color.primary.opacity(0.06)),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
            }

            let count = values.count
            guard count >= 2 else { return }

            let span = max(0.0001, maxValue - minValue)
            let capacity = max(count, SystemMonitorStore.historyCapacity)
            let stepX = w / CGFloat(max(1, capacity - 1))
            let startOffset = CGFloat(capacity - count) * stepX

            var linePath = Path()
            var fillPath = Path()
            var lastPoint = CGPoint.zero

            for (idx, raw) in values.enumerated() {
                let norm = min(1.0, max(0.0, (raw - minValue) / span))
                let x = startOffset + CGFloat(idx) * stepX
                let y = h - CGFloat(norm) * (h - 6) - 3
                let pt = CGPoint(x: x, y: y)
                if idx == 0 {
                    linePath.move(to: pt)
                    fillPath.move(to: CGPoint(x: x, y: h))
                    fillPath.addLine(to: pt)
                } else {
                    linePath.addLine(to: pt)
                    fillPath.addLine(to: pt)
                }
                lastPoint = pt
            }

            fillPath.addLine(to: CGPoint(x: lastPoint.x, y: h))
            fillPath.closeSubpath()

            ctx.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [lineColor.opacity(0.28), lineColor.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: h)
                )
            )

            ctx.stroke(
                linePath,
                with: .color(lineColor),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            )

            // 末端高亮圆点
            let dotRect = CGRect(x: lastPoint.x - 2.8, y: lastPoint.y - 2.8, width: 5.6, height: 5.6)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(lineColor))
        }
        .frame(height: height)
    }
}

/// 原生 Canvas 一次性绘制全部 CPU 核心实时负载矩阵（零多视图布局开销）。
struct PerCoreBarMatrix: View {
    let usages: [Double]
    let height: CGFloat

    init(usages: [Double], height: CGFloat = 68) {
        self.usages = usages
        self.height = height
    }

    var body: some View {
        Canvas { ctx, size in
            let count = usages.count
            guard count > 0, size.width > 10, size.height > 10 else { return }

            let spacing: CGFloat = count > 12 ? 4 : 6
            let barWidth = max(4, (size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            let barAreaHeight = size.height - 14

            for (idx, usage) in usages.enumerated() {
                let x = CGFloat(idx) * (barWidth + spacing)
                let trackRect = CGRect(x: x, y: 0, width: barWidth, height: barAreaHeight)
                ctx.fill(
                    Path(roundedRect: trackRect, cornerRadius: min(4, barWidth / 2)),
                    with: .color(Color.primary.opacity(0.07))
                )

                let clamped = min(1.0, max(0.04, usage))
                let fillH = barAreaHeight * CGFloat(clamped)
                let fillRect = CGRect(x: x, y: barAreaHeight - fillH, width: barWidth, height: fillH)
                let barColor = SystemMonitorFormatters.cpuColor(usage)
                ctx.fill(
                    Path(roundedRect: fillRect, cornerRadius: min(4, barWidth / 2)),
                    with: .linearGradient(
                        Gradient(colors: [barColor, barColor.opacity(0.65)]),
                        startPoint: CGPoint(x: x, y: fillRect.minY),
                        endPoint: CGPoint(x: x, y: fillRect.maxY)
                    )
                )

                let label = Text("\(idx + 1)")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                ctx.draw(
                    ctx.resolve(label),
                    at: CGPoint(x: x + barWidth / 2, y: size.height - 5),
                    anchor: .center
                )
            }
        }
        .frame(height: height)
    }
}

/// macOS 活动监视器同款多段圆角内存构成条。
struct MemoryCompositionBar: View {
    let memory: MemorySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let total = max(1.0, Double(memory.totalBytes))
                let w = geo.size.width
                let appW = w * min(1.0, Double(memory.appBytes) / total)
                let wiredW = w * min(1.0, Double(memory.wiredBytes) / total)
                let compW = w * min(1.0, Double(memory.compressedBytes) / total)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.08))

                    HStack(spacing: 1) {
                        if appW > 1 {
                            Rectangle().fill(Color.blue.gradient).frame(width: appW)
                        }
                        if wiredW > 1 {
                            Rectangle().fill(Color.purple.gradient).frame(width: wiredW)
                        }
                        if compW > 1 {
                            Rectangle().fill(Color.orange.gradient).frame(width: compW)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .frame(height: 9)

            HStack(spacing: 12) {
                legendDot(color: .blue, label: "App \(SystemMonitorFormatters.bytesGB(memory.appBytes))")
                legendDot(color: .purple, label: "联动 \(SystemMonitorFormatters.bytesGB(memory.wiredBytes))")
                legendDot(color: .orange, label: "压缩 \(SystemMonitorFormatters.bytesGB(memory.compressedBytes))")
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).lineLimit(1)
        }
    }
}
