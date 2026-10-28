import CoreGraphics
import Foundation

/// DisplayServices is the brightness path for panels macOS drives itself: the
/// built-in display and Apple's own external displays. It is *not* a DDC
/// replacement -- on a third-party monitor every call here fails, which is
/// exactly the signal `BrightnessController` uses to fall back to DDC.
public enum DisplayServices: SymbolProbing {
    private static let getBrightness = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    >("DisplayServicesGetBrightness", in: .displayServices)

    private static let setBrightness = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Float) -> Int32
    >("DisplayServicesSetBrightness", in: .displayServices)

    private static let getLinearBrightness = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    >("DisplayServicesGetLinearBrightness", in: .displayServices)

    private static let canChangeBrightness = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Bool
    >("DisplayServicesCanChangeBrightness", in: .displayServices)

    private static let hasAmbientLightCompensation = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Bool
    >("DisplayServicesHasAmbientLightCompensation", in: .displayServices)

    private static let ambientLightCompensationEnabled = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
    >("DisplayServicesAmbientLightCompensationEnabled", in: .displayServices)

    private static let enableAmbientLightCompensation = PrivateSymbol<
        @convention(c) (CGDirectDisplayID, Bool) -> Int32
    >("DisplayServicesEnableAmbientLightCompensation", in: .displayServices)

    private static let resetAmbientLightAll = PrivateSymbol<@convention(c) () -> Int32>(
        "DisplayServicesResetAmbientLightAll", in: .displayServices)

    /// Whether macOS will let us set brightness on this display directly.
    public static func canChangeBrightness(display: CGDirectDisplayID) -> Bool {
        canChangeBrightness.function?(display) ?? false
    }

    /// Current brightness as 0...1, or `nil` for a display macOS does not own.
    public static func brightness(display: CGDirectDisplayID) -> Float? {
        guard let function = getBrightness.function else { return nil }
        var value: Float = 0
        guard function(display, &value) == 0 else { return nil }
        return value
    }

    /// Brightness in linear light rather than the perceptual curve the slider
    /// uses. Useful when interpolating, misleading when displaying a percentage.
    public static func linearBrightness(display: CGDirectDisplayID) -> Float? {
        guard let function = getLinearBrightness.function else { return nil }
        var value: Float = 0
        guard function(display, &value) == 0 else { return nil }
        return value
    }

    public static func setBrightness(_ value: Float, for display: CGDirectDisplayID) throws {
        guard (0...1).contains(value) else {
            throw DisplayError.invalidArgument("brightness must be between 0 and 1")
        }
        let function = try setBrightness.require()
        let status = function(display, value)
        guard status == 0 else {
            throw DisplayError.apiFailure(call: "DisplayServicesSetBrightness", status: status)
        }
    }

    // MARK: Auto-brightness

    public static func hasAmbientLightCompensation(display: CGDirectDisplayID) -> Bool {
        hasAmbientLightCompensation.function?(display) ?? false
    }

    public static func isAmbientLightCompensationEnabled(display: CGDirectDisplayID) -> Bool? {
        guard let function = ambientLightCompensationEnabled.function else { return nil }
        var enabled = false
        guard function(display, &enabled) == 0 else { return nil }
        return enabled
    }

    public static func setAmbientLightCompensation(
        _ enabled: Bool, for display: CGDirectDisplayID
    ) throws {
        guard hasAmbientLightCompensation(display: display) else {
            throw DisplayError.unsupported("display \(display) has no ambient light sensor")
        }
        let function = try enableAmbientLightCompensation.require()
        let status = function(display, enabled)
        guard status == 0 else {
            throw DisplayError.apiFailure(
                call: "DisplayServicesEnableAmbientLightCompensation", status: status)
        }
    }

    /// Forget the learned auto-brightness curve on every display.
    public static func resetAmbientLightLearning() throws {
        let function = try resetAmbientLightAll.require()
        let status = function()
        guard status == 0 else {
            throw DisplayError.apiFailure(
                call: "DisplayServicesResetAmbientLightAll", status: status)
        }
    }

    // MARK: SymbolProbing

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: getBrightness.name, framework: "DisplayServices",
                isAvailable: getBrightness.isAvailable, usedFor: "built-in display brightness"),
            SymbolProbe(
                name: setBrightness.name, framework: "DisplayServices",
                isAvailable: setBrightness.isAvailable, usedFor: "built-in display brightness"),
            SymbolProbe(
                name: getLinearBrightness.name, framework: "DisplayServices",
                isAvailable: getLinearBrightness.isAvailable, usedFor: "linear brightness readout"),
            SymbolProbe(
                name: canChangeBrightness.name, framework: "DisplayServices",
                isAvailable: canChangeBrightness.isAvailable, usedFor: "brightness strategy choice"),
            SymbolProbe(
                name: hasAmbientLightCompensation.name, framework: "DisplayServices",
                isAvailable: hasAmbientLightCompensation.isAvailable, usedFor: "auto-brightness"),
            SymbolProbe(
                name: ambientLightCompensationEnabled.name, framework: "DisplayServices",
                isAvailable: ambientLightCompensationEnabled.isAvailable,
                usedFor: "auto-brightness"),
            SymbolProbe(
                name: enableAmbientLightCompensation.name, framework: "DisplayServices",
                isAvailable: enableAmbientLightCompensation.isAvailable,
                usedFor: "auto-brightness"),
            SymbolProbe(
                name: resetAmbientLightAll.name, framework: "DisplayServices",
                isAvailable: resetAmbientLightAll.isAvailable,
                usedFor: "resetting the auto-brightness curve"),
        ]
    }
}
