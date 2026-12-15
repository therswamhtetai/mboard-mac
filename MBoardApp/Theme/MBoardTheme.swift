import AppKit
import MBoardCore
import SwiftUI

enum MBoardTheme {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        })
    }

    // Exact Notion Monochrome Palette
    static let canvas = dynamic(light: (1.000, 1.000, 1.000), dark: (0.098, 0.098, 0.098))           // #FFFFFF / #191919
    static let sidebar = dynamic(light: (0.969, 0.969, 0.961), dark: (0.125, 0.125, 0.125))          // #F7F7F5 / #202020
    static let card = dynamic(light: (1.000, 1.000, 1.000), dark: (0.133, 0.133, 0.133))             // #FFFFFF / #222222
    static let cardSubtle = dynamic(light: (0.969, 0.969, 0.961), dark: (0.125, 0.125, 0.125))       // #F7F7F5 / #202020
    static let inputBackground = dynamic(light: (1.000, 1.000, 1.000), dark: (0.110, 0.110, 0.106))  // #FFFFFF / #1C1C1B

    static let primaryInk = dynamic(light: (0.098, 0.098, 0.098), dark: (0.965, 0.965, 0.961))       // #191919 / #F6F6F5
    static let secondaryInk = dynamic(light: (0.408, 0.408, 0.408), dark: (0.651, 0.651, 0.643))     // #686868 / #A6A6A4
    static let tertiaryInk = dynamic(light: (0.588, 0.584, 0.569), dark: (0.451, 0.451, 0.443))      // #969591 / #737371

    static let hairline = dynamic(light: (0.898, 0.898, 0.890), dark: (0.184, 0.184, 0.184))         // #E5E5E3 / #2F2F2F
    static let strongHairline = dynamic(light: (0.820, 0.820, 0.808), dark: (0.255, 0.255, 0.247))   // #D1D1CE / #41413F

    static let hover = dynamic(light: (0.937, 0.937, 0.929), dark: (0.165, 0.165, 0.161))            // #EFEFED / #2A2A29
    static let selected = dynamic(light: (0.914, 0.914, 0.906), dark: (0.192, 0.192, 0.188))         // #E9E9E7 / #313130

    static let primaryButtonFill = dynamic(light: (0.067, 0.067, 0.067), dark: (0.941, 0.941, 0.933)) // #111111 / #F0F0EE
    static let primaryButtonText = dynamic(light: (1.000, 1.000, 1.000), dark: (0.098, 0.098, 0.098)) // #FFFFFF / #191919
    static let secondaryButtonFill = dynamic(light: (1.000, 1.000, 1.000), dark: (0.153, 0.153, 0.149))

    static let badgeNeutralFill = dynamic(light: (0.937, 0.937, 0.929), dark: (0.173, 0.173, 0.169))
    static let destructiveInk = dynamic(light: (0.745, 0.220, 0.220), dark: (0.902, 0.439, 0.439))

    static let hudSurface = Color(red: 0.086, green: 0.086, blue: 0.086) // #161616 obsidian monochrome pill
    static let hudBorder = Color.white.opacity(0.16)
}

// MARK: - Monochrome Menu Bar Template Icon

enum MBoardMenuBarIcon {
    static let canvasSize = NSSize(width: 18, height: 18)

    static func glyphPath() -> NSBezierPath {
        // Tight-cropped scaling around double-arch MBoard "m" bounds (x: 211...813, y: 311...712)
        // so the mark spans 16.0 x 10.66 pt inside the 18x18 pt template image.
        let s: CGFloat = 16.0 / 602.0
        let rOut: CGFloat = 177.0 * s
        let rIn: CGFloat = 71.0 * s
        let rCap: CGFloat = 53.0 * s

        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: 9.0 + (x - 512.0) * s, y: 9.0 + (y - 511.5) * s)
        }

        let path = NSBezierPath()
        path.move(to: pt(211, 659))
        path.line(to: pt(211, 488))
        path.appendArc(withCenter: pt(388, 488), radius: rOut, startAngle: 180, endAngle: 315.49, clockwise: false)
        path.appendArc(withCenter: pt(636, 488), radius: rOut, startAngle: 224.51, endAngle: 0, clockwise: false)
        path.line(to: pt(813, 659))
        path.appendArc(withCenter: pt(760, 659), radius: rCap, startAngle: 0, endAngle: 180, clockwise: false)
        path.line(to: pt(707, 488))
        path.appendArc(withCenter: pt(636, 488), radius: rIn, startAngle: 0, endAngle: 180, clockwise: true)
        path.line(to: pt(565, 659))
        path.appendArc(withCenter: pt(512, 659), radius: rCap, startAngle: 0, endAngle: 180, clockwise: false)
        path.line(to: pt(459, 488))
        path.appendArc(withCenter: pt(388, 488), radius: rIn, startAngle: 0, endAngle: 180, clockwise: true)
        path.line(to: pt(317, 659))
        path.appendArc(withCenter: pt(264, 659), radius: rCap, startAngle: 0, endAngle: 180, clockwise: false)
        path.close()
        return path
    }

    static func image(for phase: DictationPhase) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: true) { _ in
            NSColor.black.setFill()
            glyphPath().fill()

            // Stationary status badge in top-right corner during recording/processing
            switch phase {
            case .recording:
                let dot = NSBezierPath(ovalIn: NSRect(x: 14.5, y: 0.5, width: 3.0, height: 3.0))
                dot.fill()
            case .transcribing, .enhancing, .translating:
                let ring = NSBezierPath(ovalIn: NSRect(x: 14.75, y: 0.75, width: 2.5, height: 2.5))
                ring.lineWidth = 1.0
                NSColor.black.setStroke()
                ring.stroke()
            default:
                break
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Reusable Notion Monochrome Controls

struct NotionCard<Content: View>: View {
    var subtle: Bool = false
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(subtle ? MBoardTheme.cardSubtle : MBoardTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
            )
    }
}

struct NotionPageHeader: View {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(MBoardTheme.primaryInk)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(MBoardTheme.secondaryInk)
            }
        }
    }
}

struct NotionSectionHeading: View {
    let title: String
    let caption: String?

    init(_ title: String, caption: String? = nil) {
        self.title = title
        self.caption = caption
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(MBoardTheme.primaryInk)
            if let caption {
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(MBoardTheme.secondaryInk)
            }
        }
    }
}

struct NotionStatusBadge: View {
    enum Style {
        case solid
        case subtle
        case outline
    }

    let text: String
    var systemImage: String? = nil
    var style: Style = .subtle

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(foreground)
        .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: style == .outline ? 1 : 0)
        )
    }

    private var foreground: Color {
        switch style {
        case .solid: return MBoardTheme.primaryButtonText
        case .subtle: return MBoardTheme.primaryInk
        case .outline: return MBoardTheme.secondaryInk
        }
    }

    private var background: Color {
        switch style {
        case .solid: return MBoardTheme.primaryButtonFill
        case .subtle: return MBoardTheme.badgeNeutralFill
        case .outline: return .clear
        }
    }

    private var borderColor: Color {
        style == .outline ? MBoardTheme.strongHairline : .clear
    }
}

struct NotionPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 12.5, weight: .medium))
            .foregroundStyle(MBoardTheme.primaryButtonText)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(minHeight: compact ? 26 : 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MBoardTheme.primaryButtonFill)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.38)
    }
}

struct NotionSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var compact: Bool = false
    var destructive: Bool = false
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 12.5, weight: .medium))
            .foregroundStyle(destructive ? MBoardTheme.destructiveInk : MBoardTheme.primaryInk)
            .padding(.horizontal, compact ? 10 : 12)
            .frame(minHeight: compact ? 26 : 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? MBoardTheme.selected : (isHovering ? MBoardTheme.hover : MBoardTheme.secondaryButtonFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .onHover { isHovering = $0 }
    }
}

struct NotionToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? MBoardTheme.primaryButtonFill : MBoardTheme.strongHairline)
                        .frame(width: 34, height: 19)
                    Circle()
                        .fill(configuration.isOn ? MBoardTheme.primaryButtonText : MBoardTheme.canvas)
                        .frame(width: 15, height: 15)
                        .padding(2)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
        }
    }
}

struct NotionProgressBar: View {
    let value: Double // 0...1

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1, max(0.02, value))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(MBoardTheme.hairline)
                Capsule()
                    .fill(MBoardTheme.primaryInk)
                    .frame(width: geo.size.width * clamped)
                    .animation(.easeOut(duration: 0.18), value: clamped)
            }
        }
        .frame(height: 5)
    }
}

struct NotionSegmentedPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    var translucent: Bool = false
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let selectedInk = translucent
            ? (isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.08))
            : MBoardTheme.primaryInk
        let unselectedInk = translucent
            ? (isDark ? Color.white.opacity(0.62) : Color(red: 0.08, green: 0.08, blue: 0.08).opacity(0.58))
            : MBoardTheme.secondaryInk
        let selectedFill = translucent
            ? (isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.12))
            : MBoardTheme.card
        let trackFill = translucent
            ? (isDark ? Color.white.opacity(0.075) : Color.black.opacity(0.05))
            : MBoardTheme.cardSubtle
        let trackBorder = translucent
            ? (isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.09))
            : MBoardTheme.hairline

        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? selectedInk : unselectedInk)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: translucent ? 6 : 5, style: .continuous)
                                .fill(isSelected ? selectedFill : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: translucent ? 6 : 5, style: .continuous)
                                .strokeBorder(isSelected && !translucent ? MBoardTheme.hairline : .clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: translucent ? 8 : 7, style: .continuous)
                .fill(trackFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: translucent ? 8 : 7, style: .continuous)
                .strokeBorder(trackBorder, lineWidth: 1)
        )
    }
}

struct NotionInputBox<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MBoardTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MBoardTheme.hairline, lineWidth: 1)
            )
    }
}
