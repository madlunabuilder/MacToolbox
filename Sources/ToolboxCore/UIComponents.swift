import SwiftUI

/// macOS 系统设置侧边栏风格的圆角实心色块图标徽标。
public struct SettingsIconBadge: View {
    public let systemName: String
    public let color: Color
    public let size: CGFloat

    public init(systemName: String, color: Color, size: CGFloat = 22) {
        self.systemName = systemName
        self.color = color
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(color.gradient)
            Image(systemName: systemName)
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

/// 轻量化状态胶囊标签。
public struct StatusPill: View {
    public let text: String
    public let color: Color

    public init(text: String, color: Color) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(color.opacity(0.15))
            )
            .foregroundStyle(color)
    }
}
