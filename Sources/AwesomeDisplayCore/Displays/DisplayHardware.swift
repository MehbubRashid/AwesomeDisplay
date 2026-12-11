import CoreGraphics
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

        /// What one reading says.
        public enum Reading: Equatable, Sendable {
            /// Nothing new: still attached, or missing too briefly to tell.
            case unchanged
            /// Missing for `readingsToConfirm` readings in a row.
            case unplugged
            /// Missing for a moment and back. That is what a blink in the
            /// monitor's power looks like, and the monitor comes back with no
            /// picture: being turned off is not the same as staying off.
            case cameBack
        }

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
        /// The watched monitors count as one: unplugged only once none of
        /// them has been attached for `readingsToConfirm` readings in a row,
        /// back as soon as any of them is again.
        public mutating func read(attached: [Identity]?) -> Reading {
            guard let attached else {
                misses = 0
                return .unchanged
            }
            let anyAttached = monitors.contains { monitor in
                attached.contains { $0.matches(monitor) }
            }
            if anyAttached {
                defer { misses = 0 }
                return misses > 0 ? .cameBack : .unchanged
            }
            misses += 1
            return misses >= Self.readingsToConfirm ? .unplugged : .unchanged
        }
    }

    /// Monitors this app turned off and has not yet seen come back on, chiefly
    /// ones that were unplugged when it turned them back on.
    ///
    /// macOS ignores turning on a monitor that is not plugged in, yet it keeps
    /// the switch-off: that stays with the display ID until the app that made
    /// it quits. Plugged back in, the monitor gets no picture, and many then
    /// go to standby and wake every few seconds looking for one. So each one
    /// is kept here until CoreGraphics lists it again, and handed back for
    /// another try once IOKit sees it attached.
    public struct LeftOff: Sendable {
        /// Tries each time the monitor is plugged in. After that it waits for
        /// the next unplug and plug-in, or for the lid to move, so a monitor
        /// that will not come on is not reconfigured every few seconds for as
        /// long as it stays attached.
        public static let triesPerPlugIn = 3

        private struct Monitor: Sendable {
            let displayID: CGDirectDisplayID
            let identity: Identity
            var tries = 0
            /// Readings in a row that did not see it.
            var misses = 0
        }

        private var monitors: [Monitor] = []

        public init() {}

        public var isEmpty: Bool { monitors.isEmpty }

        /// The displays still waiting to be seen on.
        public var displayIDs: [CGDirectDisplayID] { monitors.map(\.displayID) }

        /// Keep `displayID` until it is on again. Adding it again starts over.
        public mutating func add(_ displayID: CGDirectDisplayID, identity: Identity) {
            forget(displayID)
            monitors.append(Monitor(displayID: displayID, identity: identity))
        }

        /// Stop waiting for `displayID`: it is being turned off on purpose.
        public mutating func forget(_ displayID: CGDirectDisplayID) {
            monitors.removeAll { $0.displayID == displayID }
        }

        /// Whether `displayID` gets another try before it is next plugged in.
        public func hasTriesLeft(for displayID: CGDirectDisplayID) -> Bool {
            guard let monitor = monitors.first(where: { $0.displayID == displayID }) else {
                return false
            }
            return monitor.tries < Self.triesPerPlugIn
        }

        /// Take one reading, and return the displays to try turning on now.
        ///
        /// - Parameters:
        ///   - online: the displays CoreGraphics lists as online. One of those
        ///     is on again, whoever turned it on, and is let go.
        ///   - attached: what IOKit sees plugged in, or `nil` when it cannot
        ///     tell. Then nothing is tried.
        public mutating func displaysToTurnOn(
            online: [CGDirectDisplayID], attached: [Identity]?
        ) -> [CGDirectDisplayID] {
            monitors.removeAll { online.contains($0.displayID) }
            guard let attached else { return [] }

            var due: [CGDirectDisplayID] = []
            for index in monitors.indices {
                let identity = monitors[index].identity
                guard attached.contains(where: { $0.matches(identity) }) else {
                    // Unplugged, so the next plug-in gets tries of its own;
                    // but only once it stays away. A monitor with no picture
                    // drops out for a second every ten or so, and that is
                    // not a new plug-in.
                    monitors[index].misses += 1
                    if monitors[index].misses >= UnplugWatch.readingsToConfirm {
                        monitors[index].tries = 0
                    }
                    continue
                }
                monitors[index].misses = 0
                if monitors[index].tries < Self.triesPerPlugIn {
                    monitors[index].tries += 1
                    due.append(monitors[index].displayID)
                }
            }
            return due
        }

        /// Give every monitor its tries back. For when the lid moves: that
        /// wakes or sleeps the displays, so earlier tries say nothing about
        /// the next ones.
        public mutating func resetTries() {
            for index in monitors.indices { monitors[index].tries = 0 }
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
