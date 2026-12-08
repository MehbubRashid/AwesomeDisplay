import Foundation
import IOKit

/// The MacBook lid.
///
/// macOS publishes the lid state as `AppleClamshellState` on the power
/// management root domain -- the same property `ioreg -k AppleClamshellState`
/// prints. Reading it is a single registry lookup with no I/O to any display,
/// so polling it every couple of seconds costs nothing measurable.
public enum Clamshell {
    /// `true` when the lid is closed, `false` when it is open, and `nil` on a
    /// Mac without a lid (or if the property is missing on this macOS build).
    public static func isClosed() -> Bool? {
        guard let matching = IOServiceMatching("IOPMrootDomain") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard
            let value = IORegistryEntryCreateCFProperty(
                service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue()
        else { return nil }
        return value as? Bool
    }
}
