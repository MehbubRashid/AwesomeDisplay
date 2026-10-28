import CAwesomeDisplay
import CoreGraphics
import Foundation

/// SkyLight is the window server. Its `CGS*` and `SLS*` entry points are what
/// System Settings itself uses, which is why they see resolutions and refresh
/// rates the public `CGDisplayCopyAllDisplayModes` filters out.
public enum SkyLight: SymbolProbing {
    public typealias ConnectionID = Int32

    // MARK: Connection

    private static let mainConnectionID = PrivateSymbol<@convention(c) () -> ConnectionID>(
        "SLSMainConnectionID", in: .global)

    /// The window server connection for this process.
    public static func connectionID() throws -> ConnectionID {
        try mainConnectionID.require()()
    }

    // MARK: Display mode enumeration

    private static let getNumberOfDisplayModes = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> CGError
    >("CGSGetNumberOfDisplayModes", in: .global)

    private static let getDisplayModeDescriptionOfLength = PrivateSymbol<
        @convention(c) (
            CGDirectDisplayID, Int32, UnsafeMutablePointer<ADDisplayModeDescription>, Int32
        ) -> CGError
    >("CGSGetDisplayModeDescriptionOfLength", in: .global)

    private static let getCurrentDisplayMode = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> CGError
    >("CGSGetCurrentDisplayMode", in: .global)

    private static let configureDisplayMode = PrivateSymbol<
        @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Int32) -> CGError
    >("CGSConfigureDisplayMode", in: .global)

    private static let configureDisplayEnabled = PrivateSymbol<
        @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
    >("CGSConfigureDisplayEnabled", in: .global)

    /// Total number of modes the window server knows for `display`, hidden ones
    /// included.
    public static func numberOfDisplayModes(for display: CGDirectDisplayID) throws -> Int {
        let function = try getNumberOfDisplayModes.require()
        var count: Int32 = 0
        let status = function(display, &count)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "CGSGetNumberOfDisplayModes", status: status.rawValue)
        }
        return Int(count)
    }

    /// Raw description of one mode by index.
    public static func displayModeDescription(
        for display: CGDirectDisplayID, at index: Int
    ) throws -> ADDisplayModeDescription {
        let function = try getDisplayModeDescriptionOfLength.require()
        var description = ADDisplayModeDescription()
        let size = Int32(MemoryLayout<ADDisplayModeDescription>.size)
        let status = function(display, Int32(index), &description, size)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "CGSGetDisplayModeDescriptionOfLength", status: status.rawValue)
        }
        return description
    }

    /// Index of the mode `display` is currently running.
    public static func currentDisplayModeIndex(for display: CGDirectDisplayID) throws -> Int {
        let function = try getCurrentDisplayMode.require()
        var mode: Int32 = 0
        let status = function(display, &mode)
        guard status == .success else {
            throw DisplayError.apiFailure(call: "CGSGetCurrentDisplayMode", status: status.rawValue)
        }
        return Int(mode)
    }

    /// Stage a mode change inside a display configuration transaction.
    public static func configure(
        _ configuration: CGDisplayConfigRef, display: CGDirectDisplayID, modeIndex: Int
    ) throws {
        let function = try configureDisplayMode.require()
        let status = function(configuration, display, Int32(modeIndex))
        guard status == .success else {
            throw DisplayError.apiFailure(call: "CGSConfigureDisplayMode", status: status.rawValue)
        }
    }

    /// Stage turning a display on or off inside a configuration transaction.
    /// A disabled display stays connected but stops being part of the desktop.
    public static func configure(
        _ configuration: CGDisplayConfigRef, display: CGDirectDisplayID, enabled: Bool
    ) throws {
        let function = try configureDisplayEnabled.require()
        let status = function(configuration, display, enabled)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "CGSConfigureDisplayEnabled", status: status.rawValue)
        }
    }

    // MARK: Mode capability queries

    private static let isDisplayModeProMotion = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Int32) -> Bool
    >("SLSIsDisplayModeProMotion", in: .global)

    private static let isDisplayModeVRR = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Int32) -> Bool
    >("SLSIsDisplayModeVRR", in: .global)

    // The out-parameter is a float, not a double. Getting that wrong does not
    // crash -- it writes four bytes into eight and yields a denormal near zero,
    // which reads as a plausible-looking refresh rate.
    private static let getDisplayModeMinRefreshRate = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<Float>) -> CGError
    >("SLSGetDisplayModeMinRefreshRate", in: .global)

    public static func isProMotion(display: CGDirectDisplayID, modeIndex: Int) -> Bool {
        isDisplayModeProMotion.function?(display, Int32(modeIndex)) ?? false
    }

    public static func isVariableRefreshRate(display: CGDirectDisplayID, modeIndex: Int) -> Bool {
        isDisplayModeVRR.function?(display, Int32(modeIndex)) ?? false
    }

    /// Bottom of the variable refresh range. Equal to the mode's refresh rate
    /// on a fixed-rate display, which is how callers tell the two apart.
    public static func minimumRefreshRate(display: CGDirectDisplayID, modeIndex: Int) -> Double? {
        guard let function = getDisplayModeMinRefreshRate.function else { return nil }
        var rate: Float = 0
        guard function(display, Int32(modeIndex), &rate) == .success, rate > 0 else { return nil }
        return Double(rate)
    }

    // MARK: Geometry

    private static let setDisplayRotation = PrivateSymbol<
        @convention(c) (ConnectionID, CGDirectDisplayID, Float) -> CGError
    >("SLSSetDisplayRotation", in: .global)

    private static let displaySetUnderscan = PrivateSymbol<
        @convention(c) (ConnectionID, CGDirectDisplayID, Double) -> CGError
    >("SLSDisplaySetUnderscan", in: .global)

    /// Rotate `display` to an absolute angle. Only 0/90/180/270 are accepted by
    /// the window server.
    public static func setRotation(_ degrees: Int, for display: CGDirectDisplayID) throws {
        guard [0, 90, 180, 270].contains(degrees) else {
            throw DisplayError.invalidArgument("rotation must be 0, 90, 180 or 270")
        }
        let function = try setDisplayRotation.require()
        let status = function(try connectionID(), display, Float(degrees))
        guard status == .success else {
            throw DisplayError.apiFailure(call: "SLSSetDisplayRotation", status: status.rawValue)
        }
    }

    /// Shrink the rendered image inside the panel, for TVs that overscan.
    /// `amount` is 0 (none) to 1 (maximum).
    public static func setUnderscan(_ amount: Double, for display: CGDirectDisplayID) throws {
        guard (0...1).contains(amount) else {
            throw DisplayError.invalidArgument("underscan must be between 0 and 1")
        }
        let function = try displaySetUnderscan.require()
        let status = function(try connectionID(), display, amount)
        guard status == .success else {
            throw DisplayError.apiFailure(call: "SLSDisplaySetUnderscan", status: status.rawValue)
        }
    }

    // MARK: HDR

    private static let displaySupportsHDRMode = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Bool
    >("SLSDisplaySupportsHDRMode", in: .global)

    private static let displayIsHDRModeEnabled = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Bool
    >("SLSDisplayIsHDRModeEnabled", in: .global)

    private static let displaySetHDRModeEnabled = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Bool) -> CGError
    >("SLSDisplaySetHDRModeEnabled", in: .global)

    public static func supportsHDR(display: CGDirectDisplayID) -> Bool {
        displaySupportsHDRMode.function?(display) ?? false
    }

    public static func isHDREnabled(display: CGDirectDisplayID) -> Bool {
        displayIsHDRModeEnabled.function?(display) ?? false
    }

    public static func setHDREnabled(_ enabled: Bool, for display: CGDirectDisplayID) throws {
        guard supportsHDR(display: display) else {
            throw DisplayError.unsupported("display \(display) does not support HDR mode")
        }
        let function = try displaySetHDRModeEnabled.require()
        let status = function(display, enabled)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "SLSDisplaySetHDRModeEnabled", status: status.rawValue)
        }
    }

    // MARK: Reference presets (XDR)

    private static let displayGetPresetCount = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Int32
    >("SLSDisplayGetPresetCount", in: .global)

    private static let displayGetActivePresetIndex = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Int32
    >("SLSDisplayGetActivePresetIndex", in: .global)

    private static let displaySetActivePresetIndex = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Int32) -> CGError
    >("SLSDisplaySetActivePresetIndex", in: .global)

    private static let displayCopyPresetData = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Int32) -> Unmanaged<CFDictionary>?
    >("SLSDisplayCopyPresetData", in: .global)

    /// Number of reference modes the display offers. Pro Display XDR and the
    /// built-in XDR panels report several; everything else reports 0.
    public static func presetCount(display: CGDirectDisplayID) -> Int {
        Int(displayGetPresetCount.function?(display) ?? 0)
    }

    public static func activePresetIndex(display: CGDirectDisplayID) -> Int? {
        guard let function = displayGetActivePresetIndex.function else { return nil }
        let index = function(display)
        return index >= 0 ? Int(index) : nil
    }

    public static func setActivePresetIndex(_ index: Int, for display: CGDirectDisplayID) throws {
        let count = presetCount(display: display)
        guard count > 0 else {
            throw DisplayError.unsupported("display \(display) has no reference presets")
        }
        guard index >= 0, index < count else {
            throw DisplayError.invalidArgument("preset index must be 0..<\(count)")
        }
        let function = try displaySetActivePresetIndex.require()
        let status = function(display, Int32(index))
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "SLSDisplaySetActivePresetIndex", status: status.rawValue)
        }
    }

    /// Metadata for one preset: its name, luminance and white point.
    public static func presetData(display: CGDirectDisplayID, index: Int) -> [String: Any]? {
        guard let function = displayCopyPresetData.function else { return nil }
        guard let unmanaged = function(display, Int32(index)) else { return nil }
        return unmanaged.takeRetainedValue() as? [String: Any]
    }

    /// One reference preset, decoded.
    public struct Preset: Sendable {
        public let index: Int
        public let name: String
        public let description: String?
        /// Peak HDR luminance in nits, when the preset declares one.
        public let maximumHDRLuminance: Int?
        public let maximumSDRLuminance: Int?
        /// Whether System Settings lists this preset. The window server
        /// reports far more presets than it shows -- most are internal
        /// variants -- so this is what separates the real list from the rest.
        public let isVisible: Bool
        public let isActive: Bool
    }

    /// Every reference preset `display` reports.
    public static func presets(display: CGDirectDisplayID) -> [Preset] {
        let count = presetCount(display: display)
        guard count > 0 else { return [] }
        let active = activePresetIndex(display: display)

        return (0..<count).compactMap { index in
            guard let data = presetData(display: display, index: index) else { return nil }
            return Preset(
                index: index,
                name: (data["PresetName"] as? String) ?? "preset \(index)",
                description: data["PresetDescription"] as? String,
                maximumHDRLuminance: (data["PresetMaxHDRLuminance"] as? NSNumber)?.intValue,
                maximumSDRLuminance: (data["PresetMaxSDRLuminance"] as? NSNumber)?.intValue,
                isVisible: (data["PresetHostVisibleByDefault"] as? NSNumber)?.boolValue ?? false,
                isActive: index == active)
        }
    }

    // MARK: Misc

    private static let detectDisplaysSymbol = PrivateSymbol<@convention(c) () -> Void>(
        "SLSDetectDisplays", in: .global)

    /// Ask the window server to rescan the bus, the equivalent of the
    /// option-clicked "Detect Displays" button.
    public static func detectDisplays() {
        detectDisplaysSymbol.function?()
    }

    // MARK: SymbolProbing

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: mainConnectionID.name, framework: "SkyLight",
                isAvailable: mainConnectionID.isAvailable, usedFor: "rotation, underscan"),
            SymbolProbe(
                name: getNumberOfDisplayModes.name, framework: "SkyLight",
                isAvailable: getNumberOfDisplayModes.isAvailable, usedFor: "hidden resolutions"),
            SymbolProbe(
                name: getDisplayModeDescriptionOfLength.name, framework: "SkyLight",
                isAvailable: getDisplayModeDescriptionOfLength.isAvailable,
                usedFor: "hidden resolutions"),
            SymbolProbe(
                name: getCurrentDisplayMode.name, framework: "SkyLight",
                isAvailable: getCurrentDisplayMode.isAvailable, usedFor: "current mode readout"),
            SymbolProbe(
                name: configureDisplayMode.name, framework: "SkyLight",
                isAvailable: configureDisplayMode.isAvailable, usedFor: "applying hidden modes"),
            SymbolProbe(
                name: configureDisplayEnabled.name, framework: "SkyLight",
                isAvailable: configureDisplayEnabled.isAvailable, usedFor: "display on/off"),
            SymbolProbe(
                name: isDisplayModeProMotion.name, framework: "SkyLight",
                isAvailable: isDisplayModeProMotion.isAvailable, usedFor: "ProMotion detection"),
            SymbolProbe(
                name: isDisplayModeVRR.name, framework: "SkyLight",
                isAvailable: isDisplayModeVRR.isAvailable, usedFor: "VRR detection"),
            SymbolProbe(
                name: getDisplayModeMinRefreshRate.name, framework: "SkyLight",
                isAvailable: getDisplayModeMinRefreshRate.isAvailable,
                usedFor: "variable refresh range"),
            SymbolProbe(
                name: setDisplayRotation.name, framework: "SkyLight",
                isAvailable: setDisplayRotation.isAvailable, usedFor: "rotation"),
            SymbolProbe(
                name: displaySetUnderscan.name, framework: "SkyLight",
                isAvailable: displaySetUnderscan.isAvailable, usedFor: "underscan"),
            SymbolProbe(
                name: displaySupportsHDRMode.name, framework: "SkyLight",
                isAvailable: displaySupportsHDRMode.isAvailable, usedFor: "HDR toggle"),
            SymbolProbe(
                name: displayIsHDRModeEnabled.name, framework: "SkyLight",
                isAvailable: displayIsHDRModeEnabled.isAvailable, usedFor: "HDR toggle"),
            SymbolProbe(
                name: displaySetHDRModeEnabled.name, framework: "SkyLight",
                isAvailable: displaySetHDRModeEnabled.isAvailable, usedFor: "HDR toggle"),
            SymbolProbe(
                name: displayGetPresetCount.name, framework: "SkyLight",
                isAvailable: displayGetPresetCount.isAvailable, usedFor: "XDR presets"),
            SymbolProbe(
                name: displayGetActivePresetIndex.name, framework: "SkyLight",
                isAvailable: displayGetActivePresetIndex.isAvailable, usedFor: "XDR presets"),
            SymbolProbe(
                name: displaySetActivePresetIndex.name, framework: "SkyLight",
                isAvailable: displaySetActivePresetIndex.isAvailable, usedFor: "XDR presets"),
            SymbolProbe(
                name: displayCopyPresetData.name, framework: "SkyLight",
                isAvailable: displayCopyPresetData.isAvailable, usedFor: "XDR preset names"),
            SymbolProbe(
                name: detectDisplaysSymbol.name, framework: "SkyLight",
                isAvailable: detectDisplaysSymbol.isAvailable, usedFor: "forcing a display rescan"),
        ]
    }
}
