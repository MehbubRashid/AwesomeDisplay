import CoreGraphics
import Foundation

/// One brightness control per display, whatever it takes.
///
/// macOS has no single brightness API. Which one works depends on the panel:
///
/// | Display                        | Mechanism                      |
/// |--------------------------------|--------------------------------|
/// | Built-in, Apple externals      | DisplayServices                |
/// | Third-party answering DDC      | VCP 0x10, value read back      |
/// | Third-party accepting DDC only | VCP 0x10, value remembered here|
/// | Everything else                | gamma table (software dimming) |
///
/// This type picks one, tells you which, and gives a single 0...1 scale on
/// top. The choice is made by trying, not guessing: a display that *should*
/// do DDC but does not is common enough that capability flags cannot be
/// trusted.
///
/// The write-only row is the one that is easy to get wrong. A monitor that
/// never answers a Get VCP still obeys a Set VCP perfectly, so treating
/// silence as "no DDC" throws away working hardware brightness and quietly
/// downgrades the display to gamma dimming.
public final class BrightnessController {
    /// How brightness is actually being changed.
    public enum Mechanism: String, Sendable {
        /// `DisplayServicesSetBrightness`. Real backlight control.
        case displayServices = "DisplayServices"
        /// DDC/CI VCP 0x10. Real backlight control, and the monitor answers
        /// reads, so the current value comes from the panel itself.
        case ddc = "DDC/CI"
        /// DDC/CI VCP 0x10 on a monitor that takes commands but never answers
        /// questions. Just as real a backlight control as `ddc`; the only
        /// difference is that the current value has to be remembered here
        /// because the panel will not report it.
        case ddcWriteOnly = "DDC/CI (write-only)"
        /// Gamma table scaling. Not backlight: the panel stays as bright and
        /// the picture loses colour depth.
        case gamma = "gamma"

        /// Whether this actually changes the backlight.
        public var isHardware: Bool { self != .gamma }

        /// Whether the current value can be read back from the display.
        public var canReadBack: Bool { self != .ddcWriteOnly && self != .gamma }
    }

    public let display: DisplayInfo
    public let mechanism: Mechanism

    private let ddc: DDCController?

    private init(display: DisplayInfo, mechanism: Mechanism, ddc: DDCController?) {
        self.display = display
        self.mechanism = mechanism
        self.ddc = ddc
    }

    /// Choose a mechanism for `display`.
    ///
    /// - Parameter allowGamma: when false, a display with no hardware control
    ///   fails instead of silently falling back to software dimming. Worth
    ///   setting when the caller needs real backlight control.
    public static func open(for display: DisplayInfo, allowGamma: Bool = true) throws
        -> BrightnessController
    {
        if DisplayServices.canChangeBrightness(display: display.id),
            DisplayServices.brightness(display: display.id) != nil
        {
            return BrightnessController(
                display: display, mechanism: .displayServices, ddc: nil)
        }

        if !display.isVirtual, let controller = try? DDCController.open(for: display) {
            switch controller.probeCapability() {
            case .readWrite:
                return BrightnessController(display: display, mechanism: .ddc, ddc: controller)
            case .writeOnly:
                // A monitor that will not answer reads still dims perfectly
                // well. Refusing it here would hand a display with working
                // hardware control over to gamma dimming, which is strictly
                // worse in every way that matters.
                return BrightnessController(
                    display: display, mechanism: .ddcWriteOnly, ddc: controller)
            case .unavailable:
                break
            }
        }

        guard allowGamma else {
            throw DisplayError.unsupported(
                "\(display.name) has no hardware brightness control "
                    + "(no DisplayServices, no DDC/CI)")
        }
        return BrightnessController(display: display, mechanism: .gamma, ddc: nil)
    }

    /// Current brightness, 0...1.
    ///
    /// `nil` for gamma dimming, which has no notion of a current value beyond
    /// what we last set -- the table could have been changed by anything.
    public func brightness() throws -> Double? {
        switch mechanism {
        case .displayServices:
            return DisplayServices.brightness(display: display.id).map(Double.init)
        case .ddc:
            guard let ddc else { return nil }
            return try ddc.getVCP(VCP.luminance.code).fraction
        case .ddcWriteOnly:
            // The panel will not tell us, so the last value this machine set
            // is the best answer there is.
            return BrightnessMemory.level(for: display)
        case .gamma:
            return GammaDimming.level(for: display.id)
        }
    }

    public func setBrightness(_ value: Double) throws {
        guard (0...1).contains(value) else {
            throw DisplayError.invalidArgument("brightness must be between 0 and 1")
        }

        switch mechanism {
        case .displayServices:
            try DisplayServices.setBrightness(Float(value), for: display.id)
        case .ddc:
            guard let ddc else { throw DisplayError.noAVService(display.id) }
            // Scale against the monitor's own maximum, which is not always 100.
            let maximum = (try? ddc.getVCP(VCP.luminance.code).maximum) ?? 100
            try ddc.setVCP(VCP.luminance.code, value: UInt16((value * Double(maximum)).rounded()))
        case .ddcWriteOnly:
            guard let ddc else { throw DisplayError.noAVService(display.id) }
            // No way to ask for the maximum, so assume the near-universal 100.
            // A panel that uses a different scale will respond to the wrong
            // proportion rather than not at all, which is recoverable.
            try ddc.setVCP(
                VCP.luminance.code,
                value: UInt16((value * Double(Self.assumedMaximum)).rounded()))
            BrightnessMemory.setLevel(value, for: display)
        case .gamma:
            try GammaDimming.setLevel(value, for: display.id)
        }
    }

    /// Nudge brightness by a delta, clamped to 0...1.
    @discardableResult
    public func adjustBrightness(by delta: Double) throws -> Double {
        let current = try brightness() ?? 1
        let target = min(max(current + delta, 0), 1)
        try setBrightness(target)
        return target
    }

    /// The VCP maximum to assume when the monitor will not report one.
    /// Essentially every display uses 0...100 for luminance.
    static let assumedMaximum: UInt16 = 100

    /// Contrast, where the display supports it. DDC only.
    public func contrast() throws -> Double? {
        guard mechanism == .ddc, let ddc else { return nil }
        return try ddc.getVCP(VCP.contrast.code).fraction
    }

    public func setContrast(_ value: Double) throws {
        guard mechanism == .ddc || mechanism == .ddcWriteOnly, let ddc else {
            throw DisplayError.unsupported("contrast needs DDC/CI")
        }
        guard (0...1).contains(value) else {
            throw DisplayError.invalidArgument("contrast must be between 0 and 1")
        }
        let maximum = (try? ddc.getVCP(VCP.contrast.code).maximum) ?? Self.assumedMaximum
        try ddc.setVCP(VCP.contrast.code, value: UInt16((value * Double(maximum)).rounded()))
    }
}

/// Remembers brightness for displays that will not report their own.
///
/// A write-only monitor forgets nothing -- it keeps the value in its own
/// non-volatile memory -- but it will not tell us what that value is. Without
/// a record on this side, every launch would show a slider at some arbitrary
/// position that has no relationship to the panel. Keyed by display UUID so it
/// survives the display IDs being reassigned on reconnect.
public enum BrightnessMemory {
    private static let prefix = "ddcBrightness."

    private static let store = UserDefaults.awesomeDisplayShared

    private static func key(for display: DisplayInfo) -> String {
        prefix + (display.uuid?.uuidString ?? "\(display.vendorID)-\(display.productID)-\(display.serialNumber)")
    }

    /// Last value this machine set, or `nil` if it has never set one.
    public static func level(for display: DisplayInfo) -> Double? {
        let key = key(for: display)
        guard store.object(forKey: key) != nil else { return nil }
        return store.double(forKey: key)
    }

    public static func setLevel(_ value: Double, for display: DisplayInfo) {
        store.set(value, forKey: key(for: display))
    }
}

/// Software dimming state, kept per display.
///
/// Gamma has no readback that distinguishes "dimmed to 50%" from "calibrated
/// darker", so the level we applied is remembered here.
enum GammaDimming {
    private static let lock = NSLock()
    private static var levels: [CGDirectDisplayID: Double] = [:]

    static func level(for display: CGDirectDisplayID) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return levels[display] ?? 1
    }

    static func setLevel(_ value: Double, for display: CGDirectDisplayID) throws {
        try GammaController.apply(
            GammaController.Adjustment(brightness: value), to: display)
        lock.lock()
        levels[display] = value
        lock.unlock()
    }

    static func reset(_ display: CGDirectDisplayID) throws {
        try GammaController.reset(display)
        lock.lock()
        levels.removeValue(forKey: display)
        lock.unlock()
    }
}
