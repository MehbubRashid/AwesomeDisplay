import CoreGraphics
import Foundation

/// CoreDisplay's info dictionary is the richest identity source macOS exposes:
/// it carries the EDID-derived product name, chromaticity and physical size
/// already parsed, plus the `scale-resolutions` list that decides which HiDPI
/// modes a display is offered.
public enum CoreDisplayInfo: SymbolProbing {
    private static let createInfoDictionary = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    >("CoreDisplay_DisplayCreateInfoDictionary", in: .coreDisplay)

    /// Everything CoreDisplay knows about `display`.
    public static func dictionary(for display: CGDirectDisplayID) -> [String: Any]? {
        guard let function = createInfoDictionary.function else { return nil }
        guard let unmanaged = function(display) else { return nil }
        return unmanaged.takeRetainedValue() as? [String: Any]
    }

    /// Keys worth naming. Everything else is reachable through `dictionary`.
    public enum Key {
        public static let vendorID = "DisplayVendorID"
        public static let productID = "DisplayProductID"
        public static let serialNumber = "DisplaySerialNumber"
        public static let productName = "DisplayProductName"
        public static let weekOfManufacture = "DisplayWeekManufacture"
        public static let yearOfManufacture = "DisplayYearManufacture"
        public static let horizontalImageSize = "DisplayHorizontalImageSize"
        public static let verticalImageSize = "DisplayVerticalImageSize"
        public static let isVirtual = "kCGDisplayIsVirtualDevice"
        public static let isAirPlay = "kCGDisplayIsAirPlay"
        public static let isDigital = "IODisplayIsDigital"
        public static let uuid = "kCGDisplayUUID"
        public static let transportType = "kDisplayTransportType"
        public static let supportsUnderscan = "DisplaySupportsUnderscan"
        public static let supportsRotation = "kCGDisplaySupportsRotation"
        /// Present only when the display already offers HiDPI modes. Its
        /// absence is what "this display lacks HiDPI" means in practice.
        public static let scaleResolutions = "scale-resolutions"
        public static let referencePeakHDRLuminance = "ReferencePeakHDRLuminance"
        public static let nonReferencePeakHDRLuminance = "NonReferencePeakHDRLuminance"
        public static let referencePeakSDRLuminance = "ReferencePeakSDRLuminance"
    }

    /// The localised product name, e.g. "LG ULTRAWIDE".
    ///
    /// CoreDisplay returns a dictionary keyed by language code. Apple's own
    /// panels carry a translation for every language macOS ships, so the
    /// choice has to be deterministic -- picking "any value" gives a different
    /// name on each run, which is no way to identify a display.
    public static func productName(for display: CGDirectDisplayID) -> String? {
        guard let names = dictionary(for: display)?[Key.productName] as? [String: String] else {
            return nil
        }
        if names.count == 1 { return names.values.first }

        for language in Locale.preferredLanguages {
            if let name = names[language] { return name }
            let code = String(language.prefix(2))
            if let name = names[code] { return name }
        }
        // Deterministic last resort: English, then the first key in sorted
        // order rather than whatever the dictionary happens to yield first.
        return names["en"] ?? names["en_US"] ?? names.keys.sorted().first.flatMap { names[$0] }
    }

    /// `true` when the display already has HiDPI scaled modes available.
    public static func hasScaledResolutions(for display: CGDirectDisplayID) -> Bool {
        guard let resolutions = dictionary(for: display)?[Key.scaleResolutions] else { return false }
        return ((resolutions as? [Any])?.isEmpty == false)
    }

    // MARK: Stable identity

    /// `CGDisplayCreateUUIDFromDisplayID` is declared in ColorSync rather than
    /// CoreGraphics and is not in the Swift overlay, so it is resolved the same
    /// way as everything else private here.
    private static let createUUIDFromDisplayID = PrivateSymbol<
        @convention(c) (CGDirectDisplayID) -> Unmanaged<CFUUID>?
    >("CGDisplayCreateUUIDFromDisplayID", in: .global)

    /// A UUID that survives reboots and reconnects for the same panel, which is
    /// what per-display settings should be keyed on. `CGDirectDisplayID` is
    /// reassigned every time the display topology changes.
    public static func stableUUID(for display: CGDirectDisplayID) -> UUID? {
        guard let function = createUUIDFromDisplayID.function else { return nil }
        guard let unmanaged = function(display) else { return nil }
        let cfUUID = unmanaged.takeRetainedValue()
        guard let string = CFUUIDCreateString(nil, cfUUID) as String? else { return nil }
        return UUID(uuidString: string)
    }

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: createInfoDictionary.name, framework: "CoreDisplay",
                isAvailable: createInfoDictionary.isAvailable,
                usedFor: "display identity, product name, HiDPI eligibility")
        ]
    }
}
