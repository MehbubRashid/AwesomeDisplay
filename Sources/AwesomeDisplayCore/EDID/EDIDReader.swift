import CoreGraphics
import Foundation
import IOKit

/// Gets a display's EDID out of the system.
public enum EDIDReader {
    /// Where an EDID came from. Worth surfacing: the AV service returns what
    /// the display is reporting now, while the IORegistry copy is what macOS
    /// cached at connect time, and an override can make them differ.
    public enum Source: String, Sendable {
        case avService = "IOAVServiceCopyEDID"
        case ioRegistry = "IORegistry"
    }

    public struct Result: Sendable {
        public let edid: EDID
        public let source: Source

        public init(edid: EDID, source: Source) {
            self.edid = edid
            self.source = source
        }
    }

    /// Read `display`'s EDID, preferring the live copy from its AV service.
    public static func read(for display: DisplayInfo) throws -> Result {
        var failure: Error?

        if !display.isVirtual, let candidate = AVServiceLocator.candidate(for: display) {
            defer { IOObjectRelease(candidate.service) }
            do {
                let handle = try IOAVService.open(service: candidate.service)
                let data = try handle.copyEDID()
                return Result(edid: try EDIDParser.parse(data), source: .avService)
            } catch {
                failure = error
            }
        }

        if let data = ioRegistryEDID(for: display) {
            return Result(edid: try EDIDParser.parse(data), source: .ioRegistry)
        }

        throw failure ?? DisplayError.unsupported("no EDID is available for display \(display.id)")
    }

    /// Scan the IORegistry for an EDID blob belonging to `display`.
    ///
    /// EDIDs show up under several keys and on several classes depending on
    /// how the display is attached, and none of those entries names a
    /// `CGDirectDisplayID`. So every blob found is parsed and matched against
    /// the display's own vendor, product and serial.
    public static func ioRegistryEDID(for display: DisplayInfo) -> Data? {
        let wanted = AVServiceLocator.manufacturerCode(fromVendorNumber: display.vendorID)

        for data in allEDIDBlobs() {
            guard let edid = try? EDIDParser.parse(data) else { continue }
            if edid.productCode == UInt16(truncatingIfNeeded: display.productID),
                edid.manufacturerID == wanted
            {
                return data
            }
            if display.serialNumber != 0, edid.serialNumber == display.serialNumber {
                return data
            }
        }
        return nil
    }

    /// Keys an EDID blob is published under, across attachment types.
    private static let edidKeys = ["IODisplayEDID", "EDID", "AppleDisplayEDID"]

    /// Every EDID-looking data blob in the registry.
    private static func allEDIDBlobs() -> [Data] {
        var iterator: io_iterator_t = 0
        guard
            IORegistryCreateIterator(
                kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var blobs: [Data] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }

            for key in edidKeys {
                guard
                    let value = IORegistryEntryCreateCFProperty(
                        entry, key as CFString, kCFAllocatorDefault, 0)
                else { continue }
                if let data = value.takeRetainedValue() as? Data,
                    data.count >= EDID.blockSize
                {
                    blobs.append(data)
                }
            }

            // Some drivers nest the blob inside a Metadata dictionary rather
            // than publishing it as a top-level property.
            if let metadata = IORegistryEntryCreateCFProperty(
                entry, "Metadata" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                let data = metadata["EDID"] as? Data, data.count >= EDID.blockSize
            {
                blobs.append(data)
            }
        }
        return blobs
    }
}
