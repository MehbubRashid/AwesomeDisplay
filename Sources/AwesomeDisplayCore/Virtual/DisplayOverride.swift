import CoreGraphics
import Foundation

/// The persistent route to HiDPI: a display override plist.
///
/// macOS reads per-display overrides from
/// `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<hex>/DisplayProductID-<hex>`
/// and merges them into what CoreDisplay reports. Adding a `scale-resolutions`
/// array is what makes macOS offer HiDPI modes for real, with no virtual
/// display and no mirroring.
///
/// Unlike `HiDPIEnabler` this survives reboots, but it needs root, it is a
/// change to a system directory, and it only takes effect after a restart.
/// Generating the file is therefore separated from installing it: callers can
/// show the user exactly what would be written.
public enum DisplayOverride {
    public static let overridesDirectory =
        "/Library/Displays/Contents/Resources/Overrides"

    /// Directory and file this display's override belongs in.
    ///
    /// The vendor directory and product file are named with lowercase hex of
    /// the IDs, which is what CoreDisplay looks for.
    public static func path(for display: DisplayInfo) -> (directory: String, file: String) {
        let directory = String(
            format: "%@/DisplayVendorID-%x", overridesDirectory, display.vendorID)
        let file = String(format: "%@/DisplayProductID-%x", directory, display.productID)
        return (directory, file)
    }

    /// Build the override contents for `display`.
    ///
    /// - Parameter scaleResolutions: logical sizes to offer as HiDPI. Each is
    ///   stored as its *pixel* size with a trailing marker, which is the shape
    ///   macOS expects.
    public static func plist(
        for display: DisplayInfo, scaleResolutions: [VirtualDisplay.Specification.Resolution]
    ) -> [String: Any] {
        // Each entry is a packed struct: width, height, then flags marking it
        // as a HiDPI (2x) mode.
        let entries: [Data] = scaleResolutions.map { resolution in
            var bytes = Data()
            bytes.append(contentsOf: bigEndian(UInt32(resolution.width * 2)))
            bytes.append(contentsOf: bigEndian(UInt32(resolution.height * 2)))
            bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x01])  // 1 = HiDPI
            bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
            return bytes
        }

        return [
            "DisplayVendorID": Int(display.vendorID),
            "DisplayProductID": Int(display.productID),
            "DisplayProductName": "\(display.name) (HiDPI enabled)",
            "scale-resolutions": entries,
            // Telling macOS the panel is denser than it is removes the DPI
            // check that excluded it in the first place.
            "dspy": 1,
            "DisplayPixelDimensions": [
                "width": Int(display.pixelSize.width), "height": Int(display.pixelSize.height),
            ],
        ]
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF),
        ]
    }

    /// Default HiDPI resolutions worth offering for a display.
    ///
    /// Half the native size is the lossless 2x case; the others are the
    /// scaled options macOS normally lists alongside it, skipping anything
    /// that would come out uselessly small.
    public static func suggestedScaleResolutions(for display: DisplayInfo)
        -> [VirtualDisplay.Specification.Resolution]
    {
        let width = Int(display.pixelSize.width)
        let height = Int(display.pixelSize.height)
        guard width > 0, height > 0 else { return [] }

        let fractions = [2.0, 2.4, 3.0]
        return fractions.compactMap { fraction in
            let scaledWidth = Int((Double(width) / fraction).rounded())
            let scaledHeight = Int((Double(height) / fraction).rounded())
            guard scaledWidth >= 800, scaledHeight >= 600 else { return nil }
            // The backing store is double this, so it has to stay inside what
            // the window server will allocate.
            guard scaledWidth * 2 <= VirtualDisplay.maximumBackingSize,
                scaledHeight * 2 <= VirtualDisplay.maximumBackingSize
            else { return nil }
            return VirtualDisplay.Specification.Resolution(
                width: scaledWidth, height: scaledHeight)
        }
    }

    /// Serialise the override to XML, the format macOS reads.
    public static func serialise(_ plist: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
    }

    /// Write the override into a directory of your choosing.
    ///
    /// Pass `overridesDirectory` to install it for real, which needs root and
    /// a restart. Pass anywhere else to inspect what would be written.
    @discardableResult
    public static func write(
        _ plist: [String: Any], for display: DisplayInfo, into root: String
    ) throws -> String {
        let directory = String(format: "%@/DisplayVendorID-%x", root, display.vendorID)
        let file = String(format: "%@/DisplayProductID-%x", directory, display.productID)

        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true)
        try serialise(plist).write(to: URL(fileURLWithPath: file))
        return file
    }

    /// Whether this process could install into the system directory.
    public static var canInstall: Bool {
        getuid() == 0 && FileManager.default.isWritableFile(atPath: "/Library/Displays")
    }
}
