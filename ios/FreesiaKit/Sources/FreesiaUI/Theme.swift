#if canImport(UIKit)
import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}

/// The desktop app's dark theme (src/renderer/styles/tokens.css). The bloom is
/// the only chromatic element in the interface.
enum Theme {
    static let bg = Color(hex: 0x0b0b0d)
    static let bg2 = Color(hex: 0x111114)
    static let sheet = Color(hex: 0x141417)
    static let raise = Color.white.opacity(0.035)
    static let raise2 = Color.white.opacity(0.06)
    static let raise3 = Color.white.opacity(0.09)
    static let line = Color.white.opacity(0.075)
    static let line2 = Color.white.opacity(0.13)
    static let ink = Color(hex: 0xededf1)
    static let ink2 = Color(hex: 0xb4b4bf)
    static let ink3 = Color(hex: 0x7c7c89)
    static let ink4 = Color(hex: 0x55555f)
    static let ok = Color(hex: 0x5ee4a6)
    static let warn = Color(hex: 0xffc56b)
    static let bad = Color(hex: 0xff7a85)

    static let bloom = [Color(hex: 0x7cc4ff), Color(hex: 0xb69cff), Color(hex: 0xff9ec7), Color(hex: 0xffd48a)]
    /// The orb uses deeper hues than the UI accents so it reads as colour, not milk
    static let orb = [Color(hex: 0x4a9dff), Color(hex: 0x8f6bff), Color(hex: 0xff5fa2), Color(hex: 0xffb347)]
    static let accent = Color(hex: 0xb69cff)

    static let bloomGradient = LinearGradient(colors: bloom, startPoint: .leading, endPoint: .trailing)

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .serif) }
    static let eyebrow = Font.system(size: 11, weight: .semibold)
}

struct Card: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raise, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(Card(padding: padding)) }

    func eyebrow() -> some View {
        font(Theme.eyebrow).tracking(1.4).textCase(.uppercase).foregroundStyle(Theme.ink3)
    }

    /// Lists and forms on the graphite background instead of the system grey.
    func freesiaList() -> some View {
        scrollContentBackground(.hidden).background(Theme.bg.ignoresSafeArea())
    }
}

/// White pill, the desktop's primary button.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color(hex: 0x0b0b0d))
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .frame(maxWidth: .infinity)
            .background(Color(hex: 0xf2f2f5).opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35), in: Capsule())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(configuration.isPressed ? Theme.raise3 : Theme.raise2, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line))
    }
}

// MARK: system services

enum Clipboard {
    static func copy(_ text: String) { UIPasteboard.general.string = text }
}

@MainActor
enum Haptics {
    static var enabled = true

    static func tap() { if enabled { UIImpactFeedbackGenerator(style: .medium).impactOccurred() } }
    static func success() { if enabled { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
    static func failure() { if enabled { UINotificationFeedbackGenerator().notificationOccurred(.error) } }
}

func formatClock(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}
#endif
