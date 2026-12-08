import Foundation
import IOKit

/// What is plugged in, as opposed to what is on the desktop.
///
/// CoreGraphics cannot tell those apart for a monitor that was turned off with
/// `DisplayArrangement.setEnabled(false)`. WindowServer handles turning a
/// display off as a hot-unplug, so the display leaves the online list and
/// `CGDisplayIsOnline` reads false, exactly as if its cable had been pulled.
///
/// IOKit can. On Apple Silicon every display pipe is an `IOMobileFramebuffer`
/// entry (`AppleCLCD2` today), and the external ones are marked `external`.
/// While a monitor is attached, its pipe carries the EDID-derived
/// `DisplayAttributes` whether or not the desktop is using it; the pipe behind
/// an empty port carries none.
public enum DisplayHardware {
    /// A monitor's EDID identity.
    ///
    /// CoreGraphics and IOKit report the same three numbers for a monitor, so
    /// an identity taken from `DisplayInfo` before a display is turned off
    /// still finds the monitor in IOKit afterwards. A field is `nil` when its
    /// source did not say.
    public struct Identity: Hashable, Sendable, CustomStringConvertible {
        public var vendorID: UInt32?
        public var productID: UInt32?
        public var serialNumber: UInt32?

        public init(vendorID: UInt32?, productID: UInt32?, serialNumber: UInt32?) {
            self.vendorID = vendorID
            self.productID = productID
            self.serialNumber = serialNumber
        }

        public init(_ display: DisplayInfo) {
            self.init(
                vendorID: display.vendorID, productID: display.productID,
                serialNumber: display.serialNumber)
        }

        /// Whether two readings could be the same monitor.
        ///
        /// Only fields both sides know are compared, and 0 counts as unknown:
        /// plenty of EDIDs carry no serial number. Leaning towards a match is
        /// deliberate. Taking an attached monitor for an unplugged one costs
        /// more than the reverse.
        public func matches(_ other: Identity) -> Bool {
            Self.agree(vendorID, other.vendorID) && Self.agree(productID, other.productID)
                && Self.agree(serialNumber, other.serialNumber)
        }

        private static func agree(_ lhs: UInt32?, _ rhs: UInt32?) -> Bool {
            guard let lhs, let rhs, lhs != 0, rhs != 0 else { return true }
            return lhs == rhs
        }

        public var description: String {
            func hex(_ value: UInt32?) -> String { value.map { String(format: "%04X", $0) } ?? "?" }
            return "\(hex(vendorID)):\(hex(productID)) serial \(serialNumber.map { "\($0)" } ?? "?")"
        }
    }

    /// External monitors plugged in right now, whether they are on or off.
    ///
    /// `nil` when this Mac has no display pipes of this kind (Intel Macs), so
    /// that "none attached" and "cannot tell" stay different answers.
    public static func attachedExternalMonitors() -> [Identity]? {
        var foundPipe = false
        var seen = Set<UInt64>()
        var monitors: [Identity] = []

        for className in pipeClasses {
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching(className),
                IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
                    == KERN_SUCCESS
            else { continue }
            defer { IOObjectRelease(iterator) }

            while case let pipe = IOIteratorNext(iterator), pipe != 0 {
                defer { IOObjectRelease(pipe) }
                // The classes overlap (`AppleCLCD2` is an `IOMobileFramebuffer`),
                // so the same pipe can turn up more than once.
                var entryID: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(pipe, &entryID)
                guard seen.insert(entryID).inserted else { continue }
                foundPipe = true

                guard (property(pipe, "external") as? Bool) == true,
                    let attributes = property(pipe, "DisplayAttributes") as? [String: Any]
                else { continue }
                monitors.append(identity(fromDisplayAttributes: attributes))
            }
        }
        return foundPipe ? monitors : nil
    }

    /// Tells the monitors this app turned off being unplugged from their
    /// merely being off, one IOKit reading at a time.
    public struct UnplugWatch: Sendable {
        /// Readings in a row that must miss every watched monitor before they
        /// count as unplugged. One miss is not enough: a monitor can drop off
        /// for a moment, for instance as it goes into standby.
        public static let readingsToConfirm = 2

        /// The monitors watched, as IOKit described them when the watch began.
        public let monitors: [Identity]
        private var misses = 0

        /// Watch the displays about to be turned off, given what IOKit sees
        /// attached right now, while they are still on.
        ///
        /// Only monitors IOKit can see are watched, because only for those
        /// does disappearing from IOKit later mean anything. `nil` when that
        /// leaves nothing to watch (an Intel Mac, or a monitor IOKit describes
        /// differently); an unplug then goes unnoticed, which is the safe way
        /// to be wrong.
        public init?(turningOff displays: [Identity], attached: [Identity]?) {
            let watched = (attached ?? []).filter { monitor in
                displays.contains { $0.matches(monitor) }
            }
            guard !watched.isEmpty else { return nil }
            monitors = watched
        }

        /// Take one reading of what is attached, `nil` when IOKit cannot tell.
        /// Returns `true` once no watched monitor has been attached for
        /// `readingsToConfirm` readings in a row.
        public mutating func allUnplugged(attached: [Identity]?) -> Bool {
            guard let attached else {
                misses = 0
                return false
            }
            let anyAttached = monitors.contains { monitor in
                attached.contains { $0.matches(monitor) }
            }
            misses = anyAttached ? 0 : misses + 1
            return misses >= Self.readingsToConfirm
        }
    }

    // MARK: Registry helpers

    /// Classes a display pipe can have. `IOMobileFramebuffer` is the base;
    /// the others are named too because Apple has renamed the pipe classes
    /// across generations.
    private static let pipeClasses = [
        "IOMobileFramebuffer", "AppleCLCD2", "AppleCLCD", "IOMobileFramebufferShim",
    ]

    /// The identity in a pipe's `DisplayAttributes`. Its `ProductAttributes`
    /// hold the EDID numbers. Without them the monitor is still attached, just
    /// unnamed, and the identity matches anything.
    static func identity(fromDisplayAttributes attributes: [String: Any]) -> Identity {
        let product = attributes["ProductAttributes"] as? [String: Any] ?? [:]
        let vendor =
            number(product["LegacyManufacturerID"])
            ?? (product["ManufacturerID"] as? String).flatMap(vendorNumber(fromManufacturerCode:))
        return Identity(
            vendorID: vendor, productID: number(product["ProductID"]),
            serialNumber: number(product["SerialNumber"]))
    }

    /// The reverse of `AVServiceLocator.manufacturerCode(fromVendorNumber:)`:
    /// "GSM" packs to 0x1E6D, five bits a letter, as in EDID bytes 8 and 9.
    static func vendorNumber(fromManufacturerCode code: String) -> UInt32? {
        let letters = Array(code.unicodeScalars)
        guard letters.count == 3 else { return nil }
        var packed: UInt32 = 0
        for letter in letters {
            guard letter.value >= 65, letter.value <= 90 else { return nil }
            packed = packed << 5 | (letter.value - 64)
        }
        return packed
    }

    private static func number(_ value: Any?) -> UInt32? {
        guard let number = value as? NSNumber else { return nil }
        let raw = number.int64Value
        return (0...Int64(UInt32.max)).contains(raw) ? UInt32(raw) : nil
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
