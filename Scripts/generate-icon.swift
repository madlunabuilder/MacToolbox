#!/usr/bin/env swift
import AppKit
import Foundation

// 生成极简原生 macOS 图标 (1024x1024 PNG)，供 iconutil 转换为 AppIcon.icns。
let outputPath = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
let size = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let rect = NSRect(x: 0, y: 0, width: size, height: size)
let insetRect = rect.insetBy(dx: 76, dy: 76)
let cornerRadius: CGFloat = 200

// 深色圆角底板 + 微妙渐变
let bgPath = NSBezierPath(roundedRect: insetRect, xRadius: cornerRadius, yRadius: cornerRadius)
let gradient = NSGradient(
    starting: NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.19, green: 0.22, blue: 0.30, alpha: 1.0)
)
gradient?.draw(in: bgPath, angle: 90)

// 细微高光边框
NSColor.white.withAlphaComponent(0.14).setStroke()
bgPath.lineWidth = 8
bgPath.stroke()

// 中央暖橙色渐变闪电（代表算力与高效工具箱）
let bolt = NSBezierPath()
bolt.move(to: NSPoint(x: 560, y: 800))
bolt.line(to: NSPoint(x: 330, y: 495))
bolt.line(to: NSPoint(x: 500, y: 495))
bolt.line(to: NSPoint(x: 460, y: 224))
bolt.line(to: NSPoint(x: 694, y: 530))
bolt.line(to: NSPoint(x: 524, y: 530))
bolt.close()

let boltGradient = NSGradient(
    starting: NSColor(calibratedRed: 1.0, green: 0.56, blue: 0.18, alpha: 1.0),
    ending: NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.26, alpha: 1.0)
)
boltGradient?.draw(in: bolt, angle: 85)

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
