import AppKit
import CoreGraphics
import Foundation

/// Display names as macOS itself presents them.
///
/// `NSScreen.localizedName` is the name System Settings, the menu bar and
/// every other part of the OS uses. It is worth preferring over the EDID
/// product name because the two disagree exactly where it matters most: a
/// MacBook's internal panel reports "Color LCD" in its EDID, which is a
/// legacy string nobody recognises, while macOS calls it "Built-in Retina
/// Display".
///
/// It is not a complete replacement. `NSScreen.screens` only lists displays
/// that are part of the desktop, so an inactive or mirrored-away display has
/// no entry and the EDID name is still needed as a fallback.
public enum ScreenNames {
    private static let lock = NSLock()
    private static var cache: [CGDirectDisplayID: String] = [:]

    /// The name macOS uses, or `nil` if this display has no `NSScreen`.
    ///
    /// `NSScreen` is main-thread-only. Off the main thread this returns
    /// whatever was cached by an earlier main-thread call rather than
    /// touching AppKit, so a background caller degrades to the EDID name
    /// instead of risking a threading violation.
    public static func localizedName(for display: CGDirectDisplayID) -> String? {
        if let cached = read(display) { return cached }
        guard Thread.isMainThread else { return nil }
        refresh()
        return read(display)
    }

    /// Rebuild the map from AppKit. Main thread only; a no-op elsewhere.
    public static func refresh() {
        guard Thread.isMainThread else { return }
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            guard
                let number = screen.deviceDescription[
                    NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { continue }
            names[CGDirectDisplayID(number.uint32Value)] = screen.localizedName
        }
        lock.lock()
        cache = names
        lock.unlock()
    }

    private static func read(_ display: CGDirectDisplayID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cache[display]
    }
}
