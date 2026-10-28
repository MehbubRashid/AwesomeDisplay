import CoreGraphics
import Foundation

/// Software dimming and colour adjustment through the display's gamma table.
///
/// Every display has a lookup table between the framebuffer and the panel.
/// Scaling it down dims the picture without touching the backlight, which is
/// the only way to dim a monitor that has no DDC -- and the only way to go
/// below a panel's own minimum brightness.
///
/// The cost is colour depth: a table scaled to 30% has 30% of the levels, so
/// gradients band. For a real brightness control this is the fallback, not the
/// first choice.
public enum GammaController {
    /// Number of entries macOS uses per channel.
    public static let tableSize = 256

    /// A full gamma ramp.
    public struct Table: Sendable, Equatable {
        public var red: [CGGammaValue]
        public var green: [CGGammaValue]
        public var blue: [CGGammaValue]

        public init(red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// The identity ramp: a straight line from 0 to 1.
        public static func linear(size: Int = tableSize) -> Table {
            let ramp = (0..<size).map { CGGammaValue(Double($0) / Double(size - 1)) }
            return Table(red: ramp, green: ramp, blue: ramp)
        }

        public var count: Int { min(red.count, min(green.count, blue.count)) }

        /// Scale every entry, clamping to the valid 0...1 range.
        public func scaled(red rs: Double, green gs: Double, blue bs: Double) -> Table {
            func scale(_ values: [CGGammaValue], _ factor: Double) -> [CGGammaValue] {
                values.map { CGGammaValue(min(max(Double($0) * factor, 0), 1)) }
            }
            return Table(
                red: scale(red, rs), green: scale(green, gs), blue: scale(blue, bs))
        }
    }

    /// Adjustments applied on top of the display's own calibration.
    public struct Adjustment: Sendable, Equatable {
        /// Overall multiplier, 0...1. This is the dimming control.
        public var brightness: Double
        /// Per-channel multipliers, 0...1, for colour temperature tweaks.
        public var red: Double
        public var green: Double
        public var blue: Double

        public static let none = Adjustment(brightness: 1, red: 1, green: 1, blue: 1)

        public init(brightness: Double, red: Double = 1, green: Double = 1, blue: Double = 1) {
            self.brightness = brightness
            self.red = red
            self.green = green
            self.blue = blue
        }

        public var isIdentity: Bool { self == .none }
    }

    /// Whether this process may change gamma tables.
    ///
    /// Gamma is a property of the display, not of a window, so changing it
    /// from a background session would alter whatever the console user sees.
    /// macOS lets us try anyway, so the check is ours to make.
    public static var ownsConsole: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            // No session dictionary at all means a daemon context, not a
            // console login.
            return false
        }
        return (session["kCGSSessionOnConsoleKey"] as? Bool) ?? false
    }

    /// Read the display's current gamma table.
    public static func table(for display: CGDirectDisplayID) throws -> Table {
        var red = [CGGammaValue](repeating: 0, count: tableSize)
        var green = [CGGammaValue](repeating: 0, count: tableSize)
        var blue = [CGGammaValue](repeating: 0, count: tableSize)
        var count: UInt32 = 0

        let status = CGGetDisplayTransferByTable(
            display, UInt32(tableSize), &red, &green, &blue, &count)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "CGGetDisplayTransferByTable", status: status.rawValue)
        }
        let size = Int(count)
        return Table(
            red: Array(red.prefix(size)), green: Array(green.prefix(size)),
            blue: Array(blue.prefix(size)))
    }

    public static func setTable(_ table: Table, for display: CGDirectDisplayID) throws {
        guard ownsConsole else {
            throw DisplayError.notConsoleOwner(operation: "change the gamma table")
        }
        let size = table.count
        guard size > 0 else { throw DisplayError.invalidArgument("gamma table is empty") }

        var red = Array(table.red.prefix(size))
        var green = Array(table.green.prefix(size))
        var blue = Array(table.blue.prefix(size))

        let status = CGSetDisplayTransferByTable(display, UInt32(size), &red, &green, &blue)
        guard status == .success else {
            throw DisplayError.apiFailure(
                call: "CGSetDisplayTransferByTable", status: status.rawValue)
        }
    }

    /// Dim and tint `display` relative to its calibrated table.
    ///
    /// The baseline has to be the display's *calibrated* ramp, not whatever is
    /// loaded now -- otherwise applying 50% twice gives 25%, and the display
    /// walks darker on every call. `ColorSyncBaseline` keeps that reference.
    public static func apply(
        _ adjustment: Adjustment, to display: CGDirectDisplayID
    ) throws {
        guard (0...1).contains(adjustment.brightness),
            (0...1).contains(adjustment.red), (0...1).contains(adjustment.green),
            (0...1).contains(adjustment.blue)
        else {
            throw DisplayError.invalidArgument("gamma adjustments must be between 0 and 1")
        }

        if adjustment.isIdentity {
            try reset(display)
            return
        }

        let baseline = try ColorSyncBaseline.table(for: display)
        let adjusted = baseline.scaled(
            red: adjustment.brightness * adjustment.red,
            green: adjustment.brightness * adjustment.green,
            blue: adjustment.brightness * adjustment.blue)
        try setTable(adjusted, for: display)
    }

    /// Put `display` back to its ColorSync-calibrated table.
    public static func reset(_ display: CGDirectDisplayID) throws {
        guard ownsConsole else {
            throw DisplayError.notConsoleOwner(operation: "reset the gamma table")
        }
        ColorSyncBaseline.forget(display)
        CGDisplayRestoreColorSyncSettings()
    }

    /// Reset every display.
    public static func resetAll() throws {
        guard ownsConsole else {
            throw DisplayError.notConsoleOwner(operation: "reset gamma tables")
        }
        ColorSyncBaseline.forgetAll()
        CGDisplayRestoreColorSyncSettings()
    }
}

/// Remembers each display's calibrated gamma ramp.
///
/// Reading the live table as a baseline would compound every adjustment. The
/// calibrated ramp is recovered by asking ColorSync to restore it and reading
/// what lands, which is done once per display and then cached.
enum ColorSyncBaseline {
    private static let lock = NSLock()
    private static var cache: [CGDirectDisplayID: GammaController.Table] = [:]

    static func table(for display: CGDirectDisplayID) throws -> GammaController.Table {
        lock.lock()
        if let cached = cache[display] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // Restoring is global, so capture the baseline for this display right
        // after and cache it; subsequent adjustments never need to restore
        // again.
        CGDisplayRestoreColorSyncSettings()
        let baseline = try GammaController.table(for: display)

        lock.lock()
        cache[display] = baseline
        lock.unlock()
        return baseline
    }

    static func forget(_ display: CGDirectDisplayID) {
        lock.lock()
        cache.removeValue(forKey: display)
        lock.unlock()
    }

    static func forgetAll() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}
