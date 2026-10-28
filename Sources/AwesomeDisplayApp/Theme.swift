import AppKit
import AwesomeDisplayCore
import SwiftUI

/// The small amount of visual vocabulary this app defines for itself.
///
/// Everything else comes from the system: a menu-bar popover that invents its
/// own background, typeface or control style looks wrong next to every other
/// menu-bar item, so the platform's materials and SF Pro are the brief here.
///
/// The one place this app does spend a deliberate choice is mechanism colour.
/// Brightness can be real (the backlight) or faked (a scaled gamma table), and
/// every other display utility hides the difference behind an identical
/// slider. Here the slider's own fill says which it is.
enum Theme {
    /// Driving the actual backlight. A settled, confident colour -- not the
    /// system accent, so it reads as information rather than as "selected".
    static let hardware = Color(
        light: NSColor(red: 0.13, green: 0.56, blue: 0.56, alpha: 1),
        dark: NSColor(red: 0.33, green: 0.78, blue: 0.76, alpha: 1))

    /// Scaling the gamma table. Amber because it is a workaround: the panel is
    /// as bright as ever and the picture is losing colour depth.
    static let software = Color(
        light: NSColor(red: 0.72, green: 0.49, blue: 0.11, alpha: 1),
        dark: NSColor(red: 0.95, green: 0.72, blue: 0.33, alpha: 1))

    /// No brightness control at all.
    static let unavailable = Color.secondary

    static func color(for mechanism: BrightnessController.Mechanism?) -> Color {
        guard let mechanism else { return unavailable }
        return mechanism.isHardware ? hardware : software
    }

    /// Plain-language name for what a mechanism actually does, with the
    /// private API in parentheses for anyone who wants to know.
    static func label(for mechanism: BrightnessController.Mechanism?) -> String {
        guard let mechanism else { return "no brightness control" }
        switch mechanism {
        case .displayServices: return "backlight (DisplayServices)"
        case .ddc: return "backlight (DDC/CI)"
        case .ddcWriteOnly: return "backlight (DDC/CI, write-only)"
        case .gamma: return "software dimming (gamma table)"
        }
    }

    // MARK: Metrics

    /// Standard width for a menu-bar popover. Wide enough for a display name
    /// and a value on one line, narrow enough not to feel like a window.
    static let popoverWidth: CGFloat = 332
    static let maximumPopoverHeight: CGFloat = 560
    static let rowSpacing: CGFloat = 10
    static let horizontalPadding: CGFloat = 14
}

extension Color {
    /// A colour that follows the system appearance.
    ///
    /// A single hex value that works on a light popover is washed out on a
    /// dark one, and the reverse, so both are given explicitly.
    init(light: NSColor, dark: NSColor) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let isDark =
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return isDark ? dark : light
            })
    }
}

extension View {
    /// A value that should not reflow while a slider is being dragged.
    func steadyNumber() -> some View {
        monospacedDigit()
    }
}
