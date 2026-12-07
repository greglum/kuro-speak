import AppKit
import SwiftUI

/// Semantic design tokens for Kuro Speak on macOS 26.
/// Values describe intent (spacing, radius, tint, motion), not a specific view.
enum KuroDesign {
    // MARK: Spacing

    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24

    // MARK: Corner radii

    static let pill: CGFloat = 22
    static let card: CGFloat = 14
    static let control: CGFloat = 8

    // MARK: HUD sizing

    static let hudMinWidth: CGFloat = 290
    static let hudMaxWidth: CGFloat = 460
    static let hudExpandedMaxWidth: CGFloat = 520
    static let hudBottomMargin: CGFloat = 28
    static let meterBarCount = 7
    static let meterBarWidth: CGFloat = 3
    static let meterBarMaxHeight: CGFloat = 18
    static let meterBarMinHeight: CGFloat = 4

    // MARK: Semantic colors

    /// Calm crimson/coral for the live recording state.
    static let recordingTint = adaptive(light: 0xE5484D, dark: 0xEC6467, contrastLight: 0xB4232A, contrastDark: 0xFF8A8C)
    /// Amber for time running out and recoverable problems.
    static let warningTint = adaptive(light: 0xB45309, dark: 0xF59E0B, contrastLight: 0x9A4D00, contrastDark: 0xFFC14D)
    static let successTint = adaptive(light: 0x16A34A, dark: 0x22C55E, contrastLight: 0x0B6B2F, contrastDark: 0x5BE38A)
    static let errorTint = adaptive(light: 0xDC2626, dark: 0xF05252, contrastLight: 0xA31515, contrastDark: 0xFF8080)
    static let primaryText = Color(nsColor: .labelColor)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)
    static let hairlineBorder = Color(nsColor: .separatorColor)

    // MARK: Motion

    static let panelEnterDuration: TimeInterval = 0.16
    static let stateCrossfadeDuration: TimeInterval = 0.12
    static let meterResponseDuration: TimeInterval = 0.08

    /// State-change animation, or `nil` for an instant swap under Reduce Motion.
    static func animation(reduceMotion: Bool, duration: TimeInterval = stateCrossfadeDuration) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: duration)
    }

    // MARK: Color resolution

    private static func adaptive(light: UInt32, dark: UInt32, contrastLight: UInt32, contrastDark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let names: [NSAppearance.Name] = [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ]
            switch appearance.bestMatch(from: names) {
            case .darkAqua?: return rgb(dark)
            case .accessibilityHighContrastAqua?: return rgb(contrastLight)
            case .accessibilityHighContrastDarkAqua?: return rgb(contrastDark)
            default: return rgb(light)
            }
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
