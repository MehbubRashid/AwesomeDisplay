import CAwesomeDisplay
import CoreGraphics
import Foundation

/// Night Shift and True Tone, through CoreBrightness.
///
/// Both are system-wide rather than per-display: macOS applies them to every
/// panel that supports them. The calls go through the Objective-C shim because
/// CoreBrightness is not linked into this process.
public enum ColorModes: SymbolProbing {
    // MARK: Night Shift

    public struct NightShift: Sendable {
        /// Currently tinting the screen.
        public let isActive: Bool
        /// Switched on. Can be on but inactive, when a schedule says so.
        public let isEnabled: Bool
        /// Warmth from 0 (none) to 1 (maximum).
        public let strength: Float
    }

    public static var isNightShiftSupported: Bool { ADNightShiftSupported() }

    public static func nightShift() -> NightShift? {
        guard isNightShiftSupported else { return nil }
        var status = ADNightShiftStatus()
        guard ADNightShiftGetStatus(&status) else { return nil }
        var strength: Float = 0
        _ = ADNightShiftGetStrength(&strength)
        return NightShift(
            isActive: status.active.boolValue, isEnabled: status.enabled.boolValue,
            strength: strength)
    }

    public static func setNightShift(enabled: Bool) throws {
        guard isNightShiftSupported else {
            throw DisplayError.unsupported("this Mac does not support Night Shift")
        }
        guard ADNightShiftSetEnabled(enabled) else {
            throw DisplayError.apiFailure(call: "CBBlueLightClient.setEnabled:", status: -1)
        }
    }

    /// Set the warmth, 0...1. Enabling happens separately; setting a strength
    /// on a disabled Night Shift stores it for next time.
    public static func setNightShift(strength: Float) throws {
        guard (0...1).contains(strength) else {
            throw DisplayError.invalidArgument("Night Shift strength must be between 0 and 1")
        }
        guard isNightShiftSupported else {
            throw DisplayError.unsupported("this Mac does not support Night Shift")
        }
        guard ADNightShiftSetStrength(strength, true) else {
            throw DisplayError.apiFailure(
                call: "CBBlueLightClient.setStrength:commit:", status: -1)
        }
    }

    // MARK: True Tone

    public static var isTrueToneSupported: Bool { ADTrueToneSupported() }

    public static func isTrueToneEnabled() -> Bool? {
        guard isTrueToneSupported else { return nil }
        var enabled = ObjCBool(false)
        guard ADTrueToneGetEnabled(&enabled) else { return nil }
        return enabled.boolValue
    }

    public static func setTrueTone(enabled: Bool) throws {
        guard isTrueToneSupported else {
            throw DisplayError.unsupported("this Mac does not support True Tone")
        }
        guard ADTrueToneSetEnabled(enabled) else {
            throw DisplayError.apiFailure(call: "CBTrueToneClient.setEnabled:", status: -1)
        }
    }

    // MARK: SymbolProbing

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: "CBBlueLightClient", framework: "CoreBrightness",
                isAvailable: isNightShiftSupported, usedFor: "Night Shift"),
            SymbolProbe(
                name: "CBTrueToneClient", framework: "CoreBrightness",
                isAvailable: isTrueToneSupported, usedFor: "True Tone"),
        ]
    }
}
