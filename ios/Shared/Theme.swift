import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Wishbone design language, extended with dark-mode variants. Warm paper background, white
// cards with a soft 2pt border and a 3pt "edge" underneath, rounded type, chunky buttons.

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// "#E2335F" or "E2335F". Falls back to the primary pink.
    init(hexString: String) {
        let s = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(s, radix: 16) ?? 0xF4A7B9)
    }

    /// A colour that switches between light and dark appearance.
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let v = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
        #else
        return Color(hex: light)
        #endif
    }
}

enum Theme {
    static let background = Color.dynamic(0xFAF7F2, 0x17131A)
    static let card = Color.dynamic(0xFFFFFF, 0x231D27)
    static let sunken = Color.dynamic(0xF1ECE6, 0x2C2530)
    static let border = Color.dynamic(0xECE6DF, 0x3A3240)
    static let edge = Color.dynamic(0xE2DAD1, 0x0E0B10)
    static let text = Color.dynamic(0x2B2233, 0xF4EFF6)
    static let muted = Color.dynamic(0x6E6474, 0xB4AABA)
    static let outline = Color.dynamic(0x4F4555, 0xCFC6D4)

    static let primary = Color(hex: 0xE2335F)
    static let primaryEdge = Color(hex: 0xA8193F)
    static let primaryInk = Color.dynamic(0xC2264F, 0xFF8FAB)
    static let blue = Color(hex: 0x2374C8)
    static let blueEdge = Color(hex: 0x164F8A)
    static let success = Color(hex: 0x128A5E)
    static let successEdge = Color(hex: 0x0D6646)
    static let danger = Color.dynamic(0xB3203F, 0xFF7A93)

    struct Tint: Hashable {
        let fill: Color
        let ink: Color
    }

    static let pink = Tint(fill: .dynamic(0xFDE4EA, 0x4A2230), ink: .dynamic(0xC2264F, 0xFFB3C4))
    static let mint = Tint(fill: .dynamic(0xDDF3EA, 0x173B2E), ink: .dynamic(0x157553, 0x8FE0BE))
    static let sky = Tint(fill: .dynamic(0xE3F0FD, 0x1A3047), ink: .dynamic(0x1F6FB8, 0x9CCBFA))
    static let sun = Tint(fill: .dynamic(0xFFF1CC, 0x42351A), ink: .dynamic(0x8A5A00, 0xFFD67A))
    static let grape = Tint(fill: .dynamic(0xEFE7FB, 0x33274A), ink: .dynamic(0x6A3FB5, 0xCDB5F5))
    static let sand = Tint(fill: .dynamic(0xF1ECE6, 0x2C2530), ink: .dynamic(0x4F4555, 0xCFC6D4))

    static let cardRadius: CGFloat = 20
    static let controlRadius: CGFloat = 18
    static let dialogRadius: CGFloat = 28
    static let maxContentWidth: CGFloat = 680
    static let minTap: CGFloat = 44

    /// Pill colours offered when adding a medication (common tablet colours).
    static let pillColors: [String] = ["#FFFFFF", "#F4A7B9", "#F7C873", "#F29D52", "#E2335F", "#8FC9F0", "#2374C8",
                                       "#9AD8B5", "#128A5E", "#C7B2EE", "#B98B6E", "#9E9AA2", "#3B3440"]
}

extension Font {
    static func wb(_ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}

// MARK: - Cards

struct WBCard<Content: View>: View {
    var padding: CGFloat = 16
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(tint ?? Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 2)
            )
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(Theme.edge)
                    .offset(y: 3)
            )
    }
}

// MARK: - Buttons

/// The signature Wishbone button: a coloured face on a darker edge that sinks when pressed.
struct ChunkyButtonStyle: ButtonStyle {
    var face: Color = Theme.primary
    var edge: Color = Theme.primaryEdge
    var foreground: Color = .white
    var radius: CGFloat = Theme.controlRadius
    var depth: CGFloat = 5
    var fullWidth = true
    var height: CGFloat = 56

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.wb(.headline, .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 20)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(face))
            .offset(y: pressed ? depth - 1 : 0)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(edge)
                    .offset(y: depth)
            )
            .padding(.bottom, depth)
            .animation(.spring(response: 0.18, dampingFraction: 0.7), value: pressed)
            .onChange(of: pressed) { _, isPressed in
                if isPressed { Haptics.tap() }
            }
            .contentShape(Rectangle())
    }

    static var primary: ChunkyButtonStyle { ChunkyButtonStyle() }
    static var success: ChunkyButtonStyle { ChunkyButtonStyle(face: Theme.success, edge: Theme.successEdge) }
    static var blue: ChunkyButtonStyle { ChunkyButtonStyle(face: Theme.blue, edge: Theme.blueEdge) }
    static var quiet: ChunkyButtonStyle { ChunkyButtonStyle(face: Theme.card, edge: Theme.edge, foreground: Theme.text) }
}

/// Small tinted capsule button (filters, quick choices).
struct ChipButtonStyle: ButtonStyle {
    var selected: Bool
    var tint: Theme.Tint = Theme.pink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.wb(.subheadline, .semibold))
            .foregroundStyle(selected ? tint.ink : Theme.outline)
            .padding(.horizontal, 14)
            .frame(minHeight: Theme.minTap)
            .background(Capsule().fill(selected ? tint.fill : Theme.card))
            .overlay(Capsule().strokeBorder(selected ? tint.ink.opacity(0.35) : Theme.border, lineWidth: 2))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A rounded square icon button (header actions).
struct IconTileButton: View {
    let systemImage: String
    let label: String
    var tint: Theme.Tint = Theme.sand
    let action: () -> Void

    var body: some View {
        Button(action: { Haptics.tap(); action() }) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(tint.ink)
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(tint.fill))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Theme.border, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        IconTileButton(systemImage: "xmark", label: "Close", action: action)
    }
}

// MARK: - Small pieces

struct IconBadge: View {
    let systemImage: String
    var tint: Theme.Tint = Theme.pink
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(tint.ink)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous).fill(tint.fill))
            .accessibilityHidden(true)
    }
}

struct Tag: View {
    let text: String
    var tint: Theme.Tint = Theme.sand
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.caption.weight(.bold)) }
            Text(text).font(.wb(.caption, .bold))
        }
        .foregroundStyle(tint.ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.fill))
    }
}

struct SheetHandle: View {
    var body: some View {
        Capsule().fill(Theme.border).frame(width: 44, height: 5).padding(.top, 8).accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: String? = nil
    var body: some View {
        HStack {
            Text(title).font(.wb(.title3, .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Spacer()
            if let trailing { Text(trailing).font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.muted) }
        }
    }
}

/// A 56pt text field with a 2pt border that turns pink when focused.
struct BorderedField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    var keyboard: UIKeyboardType = .default
    var autocapitalization: TextInputAutocapitalization = .sentences
    var axis: Axis = .horizontal
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.outline)
            TextField(prompt, text: $text, axis: axis)
                .font(.wb(.body))
                .keyboardType(keyboard)
                .textInputAutocapitalization(autocapitalization)
                .focused($focused)
                .padding(.horizontal, 16)
                .padding(.vertical, axis == .vertical ? 14 : 0)
                .frame(minHeight: 56)
                .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .strokeBorder(focused ? Theme.primary : Theme.border, lineWidth: 2))
                .accessibilityLabel(title)
        }
    }
}

/// Calm placeholder for empty lists.
struct EmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var tint: Theme.Tint = Theme.grape
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            IconBadge(systemImage: systemImage, tint: tint, size: 64)
            Text(title).font(.wb(.title3, .bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            Text(message).font(.wb(.body)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(ChunkyButtonStyle(fullWidth: false))
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Inline status banner for offline / error / info states.
struct StatusBanner: View {
    enum Kind { case info, warning, error, success, offline }
    let kind: Kind
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    private var style: (String, Theme.Tint) {
        switch kind {
        case .info: return ("info.circle.fill", Theme.sky)
        case .warning: return ("exclamationmark.triangle.fill", Theme.sun)
        case .error: return ("xmark.octagon.fill", Theme.pink)
        case .success: return ("checkmark.circle.fill", Theme.mint)
        case .offline: return ("wifi.slash", Theme.sand)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: style.0).foregroundStyle(style.1.ink).font(.body.weight(.bold)).accessibilityHidden(true)
            Text(text).font(.wb(.subheadline, .medium)).foregroundStyle(style.1.ink).frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action).font(.wb(.subheadline, .bold)).foregroundStyle(style.1.ink)
                    .frame(minHeight: Theme.minTap)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(style.1.fill))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Liquid Glass (iOS 26) with material and solid fallbacks

struct GlassBackground: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Theme.card))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            #else
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            #endif
        }
    }
}

extension View {
    func glassBackground(cornerRadius: CGFloat = 24) -> some View {
        modifier(GlassBackground(cornerRadius: cornerRadius))
    }

    /// Centres content and caps its width on large screens.
    func readableWidth() -> some View {
        frame(maxWidth: Theme.maxContentWidth).frame(maxWidth: .infinity)
    }
}

// MARK: - Haptics

enum Haptics {
    static func tap() {
        #if canImport(UIKit) && !WIDGET_EXTENSION
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func success() {
        #if canImport(UIKit) && !WIDGET_EXTENSION
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func warning() {
        #if canImport(UIKit) && !WIDGET_EXTENSION
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }
}
