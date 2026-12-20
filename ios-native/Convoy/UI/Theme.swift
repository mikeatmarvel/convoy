import SwiftUI

/// Convoy's design tokens (design/tokens.json). Colors follow light and dark mode.
extension Color {
    static let brand = Color(light: "#1A73E8", dark: "#8AB4F8")
    static let brandStrong = Color(light: "#1557B0", dark: "#AECBFA")
    static let onBrand = Color(light: "#FFFFFF", dark: "#0B1F3A")
    static let brandTint = Color(light: "#E8F0FE", dark: "#1C2B45")
    static let surface = Color(light: "#FFFFFF", dark: "#121417")
    static let surfaceRaised = Color(light: "#F6F7F9", dark: "#1E2125")
    static let ink = Color(light: "#1B1F24", dark: "#E8EAED")
    static let inkMuted = Color(light: "#5F6368", dark: "#9AA0A6")
    static let hairline = Color(light: "#DADCE0", dark: "#3C4043")
    static let danger = Color(light: "#C5221F", dark: "#F28B82")
    static let success = Color(light: "#188038", dark: "#81C995")
    static let pausedBg = Color(light: "#FEF7E0", dark: "#3A2F0B")

    init(light: String, dark: String) {
        self.init(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }
}

/// Plus Jakarta Sans at the design system's sizes, scaling with Dynamic Type.
enum TextRole {
    case display, titleLg, title, body, status, label

    var spec: (size: CGFloat, weight: Int, style: UIFont.TextStyle) {
        switch self {
        case .display: return (34, 800, .largeTitle)
        case .titleLg: return (24, 700, .title2)
        case .title: return (17, 600, .headline)
        case .body: return (15, 400, .body)
        case .status: return (13, 400, .footnote)
        case .label: return (14, 600, .subheadline)
        }
    }
}

private struct ConvoyText: ViewModifier {
    let role: TextRole
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        let s = role.spec
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        content.font(Font(UIFont.convoy(UIFontMetrics(forTextStyle: s.style).scaledValue(for: s.size, compatibleWith: traits), weight: s.weight)))
    }
}

extension View {
    func text(_ role: TextRole) -> some View { modifier(ConvoyText(role: role)) }

    /// Anything floating over the map.
    func floating(_ shape: some Shape) -> some View {
        background(Color.surface, in: shape).shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}

/// The one main action on a screen.
struct PrimaryButton: ButtonStyle {
    var danger = false
    /// As wide as its text, to sit beside something.
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .text(compact ? .label : .title)
            .padding(.horizontal, compact ? 18 : 0)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 48 : 52)
            .foregroundStyle(danger ? Color(light: "#FFFFFF", dark: "#121417") : Color.onBrand)
            .background(danger ? Color.danger : Color.brand, in: Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

struct TonalButton: ButtonStyle {
    var danger = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .text(.label)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .foregroundStyle(danger ? Color.danger : Color.brandStrong)
            .background(danger ? Color.surfaceRaised : Color.brandTint, in: Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// A person's badge, identical to their pin on every Convoy map.
struct Badge: View {
    let acct: String
    let handle: String?
    let color: String?
    var live = false
    var size: CGFloat = 44
    @Environment(\.displayScale) private var scale

    var body: some View {
        Image(uiImage: PinImage.render(.person(PinPalette.initials(handle)), hex: PinPalette.hex(acct: acct, chosen: color), live: live, size: size, scale: scale))
            .accessibilityHidden(true)
    }
}

/// A page inside a sheet: title, close button, content.
struct SheetPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                    }
                }
        }
        .tint(.brand)
        .overlay(alignment: .bottom) { NoticeBanner(edge: .bottom) } // the app's own is behind the sheet
    }
}
