import CAwesomeDisplay
import CoreGraphics
import Foundation

/// The system brightness/volume HUD.
///
/// Reusing the real HUD rather than drawing our own is what makes a DDC
/// brightness change feel native: same glyph, same placement, same fade.
public enum NativeOSD: SymbolProbing {
    public enum Glyph: Sendable {
        case brightness
        case contrast
        case volume
        case muted
        /// The slashed-display glyph, for "this display has no DDC control".
        case unavailable

        var rawImage: Int64 {
            switch self {
            case .brightness: return Int64(ADOSDImage.brightness.rawValue)
            case .contrast: return Int64(ADOSDImage.contrast.rawValue)
            case .volume: return Int64(ADOSDImage.volume.rawValue)
            case .muted: return Int64(ADOSDImage.muted.rawValue)
            case .unavailable: return Int64(ADOSDImage.noDisplay.rawValue)
            }
        }
    }

    /// Number of segments the real HUD draws. Matching it keeps our bar from
    /// looking subtly different to the system's.
    public static let chicletCount = 16

    /// Whether OSD.framework loaded and `OSDManager` still answers the
    /// selector we need. Draws nothing, so it is safe to call from `doctor`.
    public static var isAvailable: Bool { ADOSDAvailable() }

    /// Show `glyph` on `display` with a bar filled to `value` (0...1).
    @discardableResult
    public static func show(
        _ glyph: Glyph, on display: CGDirectDisplayID, value: Double? = nil
    ) -> Bool {
        guard let value else {
            return ADOSDShowImage(glyph.rawImage, display, 0, 0)
        }
        let clamped = min(max(value, 0), 1)
        let filled = UInt32((clamped * Double(chicletCount)).rounded())
        return ADOSDShowImage(glyph.rawImage, display, filled, UInt32(chicletCount))
    }

    @discardableResult
    public static func showUnavailable(on display: CGDirectDisplayID) -> Bool {
        ADOSDShowUnavailable(display)
    }

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: "OSDManager", framework: "OSD", isAvailable: isAvailable,
                usedFor: "the native brightness/volume HUD")
        ]
    }
}
