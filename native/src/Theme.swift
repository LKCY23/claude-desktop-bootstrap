import AppKit
import SwiftUI

enum SemanticTone: Equatable {
    case positive, warning, danger, accent, neutral
}

enum BootstrapBrand {
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.90, green: 0.49, blue: 0.32)   // #E57D52 warm terracotta (dark)
            : Color(red: 0.76, green: 0.34, blue: 0.17)   // #C2572C warm terracotta (light)
    }

    static func statusColor(_ tone: SemanticTone, scheme: ColorScheme) -> Color {
        switch tone {
        case .positive: return scheme == .dark ? .green : Color(red: 0.08, green: 0.50, blue: 0.22)
        case .warning: return scheme == .dark ? .orange : Color(red: 0.68, green: 0.36, blue: 0.0)
        case .danger: return scheme == .dark ? .red : Color(red: 0.78, green: 0.14, blue: 0.14)
        case .accent: return accent(scheme)
        case .neutral: return .secondary
        }
    }

    static func heroWash(_ scheme: ColorScheme) -> Color {
        accent(scheme).opacity(scheme == .dark ? 0.14 : 0.08)
    }
}

struct AppleIconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color.opacity(0.84), color],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: systemImage)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

struct StatusDotLabel: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    let tone: SemanticTone

    var body: some View {
        let color = BootstrapBrand.statusColor(tone, scheme: scheme)
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            if !text.isEmpty {
                Text(text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(color)
            }
        }
    }
}

struct StatusPill: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    let tone: SemanticTone

    var body: some View {
        let color = BootstrapBrand.statusColor(tone, scheme: scheme)
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(scheme == .dark ? 0.20 : 0.12)))
    }
}

struct MetricSummaryCell: View {
    let title: String
    let value: String
    let subtitle: String
    let tone: SemanticTone
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tone == .neutral ? .primary : BootstrapBrand.statusColor(tone, scheme: scheme))
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum MenuBarState: Equatable {
    case ready
    case busy
    case attention
}

/// Crisp 18x18pt monochrome macOS template vector icon for the menu bar.
enum BootstrapMenuBarIcon {
    static let canvasSize = NSSize(width: 18, height: 18)

    static func image(for state: MenuBarState) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            // Rounded console frame with inner chevron prompt `>_`
            let frameRect = CGRect(x: 2.0, y: 2.5, width: 14.0, height: 13.0)
            let framePath = CGPath(roundedRect: frameRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
            ctx.setLineWidth(1.55)
            ctx.addPath(framePath)
            ctx.strokePath()

            // Prompt chevron `>`
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 5.2, y: 11.2))
            ctx.addLine(to: CGPoint(x: 8.2, y: 9.0))
            ctx.addLine(to: CGPoint(x: 5.2, y: 6.8))
            ctx.strokePath()

            // Underscore cursor `_`
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 9.6, y: 6.8))
            ctx.addLine(to: CGPoint(x: 12.8, y: 6.8))
            ctx.strokePath()

            if state == .attention {
                // Small corner dot indicator for attention
                ctx.fillEllipse(in: CGRect(x: 13.2, y: 12.8, width: 3.4, height: 3.4))
            } else if state == .busy {
                // Small active pulse dot in top-right inside frame
                ctx.fillEllipse(in: CGRect(x: 11.4, y: 11.0, width: 2.3, height: 2.3))
            }

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = state == .attention
            ? "Claude Bootstrap 需要关注"
            : (state == .busy ? "Claude Bootstrap 处理中" : "Claude Bootstrap")
        return image
    }
}
