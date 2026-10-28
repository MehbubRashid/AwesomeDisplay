import CoreGraphics
import Foundation
import IOKit

/// Finds the `DCPAVServiceProxy` that belongs to a given display.
///
/// On Apple Silicon a monitor's I²C bus hangs off the display coprocessor
/// (DCP), and the only handle to it is a `DCPAVServiceProxy` in the IORegistry.
/// Nothing in that entry names a `CGDirectDisplayID`, so the pairing is done
/// structurally: walking the IOService plane depth-first, each display's
/// `AppleCLCD2` framebuffer entry is immediately followed by its own proxy.
/// The framebuffer entry carries EDID-derived product attributes, which is what
/// lets a proxy be tied back to a display ID.
public enum AVServiceLocator {
    /// One `DCPAVServiceProxy` and whatever we know about the display in front
    /// of it.
    public struct Candidate {
        public let service: io_service_t
        /// `Embedded` for the built-in panel, `External` for everything else.
        public let location: String
        public let manufacturerCode: String?
        public let productID: UInt32?
        public let serialNumber: UInt32?
        public let productName: String?
        /// Position among the external proxies, in registry order. Used as the
        /// last-resort pairing when product attributes are missing.
        public let externalIndex: Int?

        public var isEmbedded: Bool { location == "Embedded" }
    }

    /// Service classes that represent a display pipe. Newest first: Apple
    /// renamed this across generations and a Mac can have more than one.
    private static let framebufferClasses: Set<String> = [
        "AppleCLCD2", "AppleCLCD", "IOMobileFramebufferShim",
    ]

    private static let proxyClass = "DCPAVServiceProxy"

    /// Every AV service proxy in the registry, in traversal order.
    public static func candidates() -> [Candidate] {
        var iterator: io_iterator_t = 0
        guard
            IORegistryCreateIterator(
                kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var results: [Candidate] = []
        // Attributes of the framebuffer entry we most recently walked past.
        var pending: (code: String?, productID: UInt32?, serial: UInt32?, name: String?) = (
            nil, nil, nil, nil
        )
        var externalIndex = 0

        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let className = className(of: entry) else { continue }

            if framebufferClasses.contains(className) {
                pending = productAttributes(of: entry)
                continue
            }

            guard className == proxyClass else { continue }

            let location =
                property(entry, "Location") as? String ?? (pending.code == nil ? "" : "External")
            let isExternal = location != "Embedded"

            // The service has to outlive the iterator, so take a reference.
            IOObjectRetain(entry)
            results.append(
                Candidate(
                    service: entry,
                    location: location,
                    manufacturerCode: pending.code,
                    productID: pending.productID,
                    serialNumber: pending.serial,
                    productName: pending.name,
                    externalIndex: isExternal ? externalIndex : nil))

            if isExternal { externalIndex += 1 }
            pending = (nil, nil, nil, nil)
        }
        return results
    }

    /// The proxy for `display`, or `nil` when it has none.
    ///
    /// Matching runs strongest-evidence first: serial number, then product ID
    /// plus manufacturer, then the embedded/external split, and finally
    /// registry order among external displays.
    public static func candidate(for display: DisplayInfo) -> Candidate? {
        let all = candidates()
        guard !all.isEmpty else { return nil }

        if display.isBuiltin {
            return all.first(where: \.isEmbedded)
        }

        let external = all.filter { !$0.isEmbedded }
        guard !external.isEmpty else { return nil }

        if display.serialNumber != 0,
            let match = external.first(where: { $0.serialNumber == display.serialNumber })
        {
            return match
        }

        let code = manufacturerCode(fromVendorNumber: display.vendorID)
        if let match = external.first(where: {
            $0.productID == display.productID && $0.manufacturerCode == code
        }) {
            return match
        }

        if let match = external.first(where: { $0.productID == display.productID }) {
            return match
        }

        // Last resort: line external displays up in registry order against the
        // order CoreGraphics reports them. Right for the common single-external
        // case, a guess beyond that -- which is why it is last.
        let externalDisplays = DisplayRegistry.displays().filter { !$0.isBuiltin && !$0.isVirtual }
        if let position = externalDisplays.firstIndex(where: { $0.id == display.id }),
            position < external.count
        {
            return external[position]
        }
        return nil
    }

    /// Open an `IOAVService` for `display`.
    public static func openService(for display: DisplayInfo) throws -> IOAVServiceHandle {
        guard let candidate = candidate(for: display) else {
            throw DisplayError.noAVService(display.id)
        }
        defer { IOObjectRelease(candidate.service) }
        return try IOAVService.open(service: candidate.service)
    }

    // MARK: Registry helpers

    private static func className(of entry: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard IOObjectGetClass(entry, &buffer) == KERN_SUCCESS else { return nil }
        return String(cString: buffer)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        guard
            let value = IORegistryEntryCreateCFProperty(
                entry, key as CFString, kCFAllocatorDefault, 0)
        else { return nil }
        return value.takeRetainedValue()
    }

    private static func productAttributes(
        of entry: io_registry_entry_t
    ) -> (code: String?, productID: UInt32?, serial: UInt32?, name: String?) {
        guard let attributes = property(entry, "DisplayAttributes") as? [String: Any],
            let product = attributes["ProductAttributes"] as? [String: Any]
        else { return (nil, nil, nil, nil) }

        // `ManufacturerID` is the EDID three-letter code on external displays
        // but a MAC-style OUI on Apple's own panels; only the former is useful
        // for matching, and the embedded/external split covers the rest.
        let code = product["ManufacturerID"] as? String
        let productID = (product["ProductID"] as? NSNumber).flatMap { number -> UInt32? in
            let value = number.uint64Value
            return value <= UInt64(UInt32.max) ? UInt32(value) : nil
        }
        let serial = (product["SerialNumber"] as? NSNumber).flatMap { number -> UInt32? in
            let value = number.uint64Value
            return value <= UInt64(UInt32.max) ? UInt32(value) : nil
        }
        return (code, productID, serial, product["ProductName"] as? String)
    }

    /// Decode `CGDisplayVendorNumber` back into its EDID three-letter code.
    /// The number is the packed 5-bits-per-letter field straight out of EDID
    /// bytes 8 and 9.
    public static func manufacturerCode(fromVendorNumber vendor: UInt32) -> String {
        let packed = UInt16(truncatingIfNeeded: vendor)
        let letters = [(packed >> 10) & 0x1F, (packed >> 5) & 0x1F, packed & 0x1F]
        return String(
            letters.map { value -> Character in
                guard value >= 1, value <= 26 else { return "?" }
                return Character(UnicodeScalar(UInt8(value) + 64))
            })
    }
}
