import CoreGraphics
import Foundation

/// A snapshot of one display's identity and geometry.
///
/// Built from public CoreGraphics calls plus CoreDisplay's info dictionary.
/// Everything here is read-only and cheap; nothing in this type touches I²C.
public struct DisplayInfo: Identifiable, Sendable {
    public let id: CGDirectDisplayID

    /// Stable across reboots and reconnects for the same physical panel, which
    /// is what settings should be keyed on. `id` is reassigned by macOS.
    public let uuid: UUID?

    /// What macOS calls this display, e.g. "LG ULTRAWIDE" or "Built-in Retina
    /// Display". Taken from `NSScreen` where possible so it matches System
    /// Settings, falling back to the EDID product name.
    public let name: String

    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32

    public let isBuiltin: Bool
    public let isMain: Bool
    public let isActive: Bool
    public let isOnline: Bool
    public let isAsleep: Bool

    /// A display we or another app synthesised with `CGVirtualDisplay`.
    public let isVirtual: Bool
    public let isAirPlay: Bool

    /// Desktop rectangle in points.
    public let bounds: CGRect
    /// Backing store size in pixels.
    public let pixelSize: CGSize
    /// Panel size in millimetres, as reported by the EDID.
    public let physicalSize: CGSize

    public let rotation: Double

    public let isMirrored: Bool
    /// When mirroring, the display being mirrored.
    public let mirrorsDisplay: CGDirectDisplayID?

    /// `true` when macOS already offers HiDPI (scaled) modes here. The whole
    /// point of the HiDPI feature is the displays where this is `false`.
    public let hasScaledResolutions: Bool

    public let supportsHDR: Bool
    public let isHDREnabled: Bool

    public let weekOfManufacture: Int?
    public let yearOfManufacture: Int?

    /// Diagonal in inches, derived from the EDID physical size. `nil` when the
    /// display does not report a size (common for projectors and TVs).
    public var diagonalInches: Double? {
        guard physicalSize.width > 0, physicalSize.height > 0 else { return nil }
        let mm = (physicalSize.width * physicalSize.width
            + physicalSize.height * physicalSize.height).squareRoot()
        return mm / 25.4
    }

    /// Backing scale factor: 2 on a HiDPI mode, 1 on a native one.
    public var backingScaleFactor: Double {
        guard bounds.width > 0 else { return 1 }
        return pixelSize.width / bounds.width
    }

    /// Pixels per inch of the physical panel.
    public var ppi: Double? {
        guard physicalSize.width > 0 else { return nil }
        return pixelSize.width / (physicalSize.width / 25.4)
    }

    /// A short label for the CLI and the menu.
    public var displayLabel: String {
        var tags: [String] = []
        if isBuiltin { tags.append("built-in") }
        if isVirtual { tags.append("virtual") }
        if isAirPlay { tags.append("airplay") }
        if isMain { tags.append("main") }
        if isMirrored { tags.append("mirrored") }
        return tags.isEmpty ? name : "\(name) (\(tags.joined(separator: ", ")))"
    }
}

extension DisplayInfo {
    /// Read everything about `display` right now.
    public init(display: CGDirectDisplayID) {
        let info = CoreDisplayInfo.dictionary(for: display)

        self.id = display

        self.uuid = CoreDisplayInfo.stableUUID(for: display)

        self.vendorID = CGDisplayVendorNumber(display)
        self.productID = CGDisplayModelNumber(display)
        self.serialNumber = CGDisplaySerialNumber(display)

        self.isBuiltin = CGDisplayIsBuiltin(display) != 0
        self.isMain = CGDisplayIsMain(display) != 0
        self.isActive = CGDisplayIsActive(display) != 0
        self.isOnline = CGDisplayIsOnline(display) != 0
        self.isAsleep = CGDisplayIsAsleep(display) != 0

        self.isVirtual = (info?[CoreDisplayInfo.Key.isVirtual] as? Bool) ?? false
        self.isAirPlay = (info?[CoreDisplayInfo.Key.isAirPlay] as? Bool) ?? false

        self.bounds = CGDisplayBounds(display)

        // `CGDisplayPixelsWide` reports the logical size on a virtual display
        // even when it is running a 2x mode, which makes the backing scale
        // read as 1. The current mode knows both sizes, so ask it first.
        if let mode = CGDisplayCopyDisplayMode(display), mode.pixelWidth > 0 {
            self.pixelSize = CGSize(width: Double(mode.pixelWidth), height: Double(mode.pixelHeight))
        } else {
            self.pixelSize = CGSize(
                width: Double(CGDisplayPixelsWide(display)),
                height: Double(CGDisplayPixelsHigh(display)))
        }
        self.physicalSize = CGDisplayScreenSize(display)
        self.rotation = CGDisplayRotation(display)

        self.isMirrored = CGDisplayIsInMirrorSet(display) != 0
        let mirrorSource = CGDisplayMirrorsDisplay(display)
        self.mirrorsDisplay = mirrorSource == kCGNullDirectDisplay ? nil : mirrorSource

        self.hasScaledResolutions = CoreDisplayInfo.hasScaledResolutions(for: display)
        self.supportsHDR = SkyLight.supportsHDR(display: display)
        self.isHDREnabled = SkyLight.isHDREnabled(display: display)

        self.weekOfManufacture = (info?[CoreDisplayInfo.Key.weekOfManufacture] as? NSNumber)?.intValue
        self.yearOfManufacture = (info?[CoreDisplayInfo.Key.yearOfManufacture] as? NSNumber)?.intValue

        // Prefer the name macOS shows everywhere else. The EDID product name
        // is the fallback, not the first choice: a MacBook's internal panel
        // calls itself "Color LCD" there, which matches nothing the user has
        // ever seen on screen.
        if let name = ScreenNames.localizedName(for: display) {
            self.name = name
        } else if let name = CoreDisplayInfo.productName(for: display) {
            self.name = name
        } else if CGDisplayIsBuiltin(display) != 0 {
            self.name = "Built-in Display"
        } else {
            self.name = String(format: "Display %04X:%04X", CGDisplayVendorNumber(display),
                               CGDisplayModelNumber(display))
        }
    }
}
