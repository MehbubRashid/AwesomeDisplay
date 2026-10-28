import CoreGraphics
import Foundation

/// A parsed EDID (Extended Display Identification Data) blob.
///
/// Every monitor burns one of these into an EEPROM; it is where the vendor,
/// model, physical size and supported timings come from. macOS re-exposes bits
/// of it through CoreDisplay, but only the raw blob has the detailed timings
/// and the exact bytes a custom-EDID override has to preserve.
///
/// Parsing is pure: it takes bytes and returns a value, with no system calls.
/// That makes it the one part of this project that can be tested exhaustively.
public struct EDID: Sendable, Equatable {
    public static let blockSize = 128

    /// The raw bytes, base block plus any extensions.
    public let raw: Data

    public let manufacturerID: String
    public let productCode: UInt16
    public let serialNumber: UInt32
    public let weekOfManufacture: Int?
    public let yearOfManufacture: Int
    public let version: (major: Int, minor: Int)

    public let isDigital: Bool
    /// Bits per colour channel, when the display reports it (EDID 1.4 digital).
    public let bitDepth: Int?
    public let videoInterface: VideoInterface?

    /// Physical size in centimetres, as stored. Zero means "not reported",
    /// which projectors and some TVs do.
    public let widthCentimetres: Int
    public let heightCentimetres: Int

    public let gamma: Double?
    public let supportsStandby: Bool
    public let supportsSuspend: Bool
    public let supportsLowPower: Bool
    public let isSRGBDefault: Bool
    public let hasPreferredTiming: Bool
    public let supportsContinuousFrequency: Bool

    /// Name from the 0xFC monitor descriptor, when present.
    public let monitorName: String?
    /// Serial string from the 0xFF descriptor, which is often more specific
    /// than the numeric serial.
    public let serialText: String?
    public let unspecifiedText: [String]
    public let rangeLimits: RangeLimits?

    public let detailedTimings: [DetailedTiming]
    public let standardTimings: [StandardTiming]
    public let establishedTimings: [EstablishedTiming]

    public let extensionBlockCount: Int
    /// Checksum state of each 128-byte block, base block first.
    public let blockChecksumsValid: [Bool]

    public var isValid: Bool { blockChecksumsValid.allSatisfy { $0 } }

    /// Physical size in millimetres. Prefers the preferred detailed timing's
    /// image size, which is finer-grained than the centimetre fields.
    public var physicalSizeMillimetres: CGSize {
        if let timing = detailedTimings.first,
            timing.horizontalImageSizeMillimetres > 0, timing.verticalImageSizeMillimetres > 0
        {
            return CGSize(
                width: Double(timing.horizontalImageSizeMillimetres),
                height: Double(timing.verticalImageSizeMillimetres))
        }
        return CGSize(width: Double(widthCentimetres * 10), height: Double(heightCentimetres * 10))
    }

    public var diagonalInches: Double? {
        let size = physicalSizeMillimetres
        guard size.width > 0, size.height > 0 else { return nil }
        return (size.width * size.width + size.height * size.height).squareRoot() / 25.4
    }

    /// The best human-readable name: the monitor descriptor if present, else
    /// the manufacturer and product code.
    public var displayName: String {
        monitorName ?? String(format: "%@ %04X", manufacturerID, productCode)
    }

    /// Two EDIDs are the same when their bytes are. Everything else on this
    /// type is derived from `raw`, so comparing the blob is both cheaper and
    /// stricter than comparing fields.
    public static func == (lhs: EDID, rhs: EDID) -> Bool { lhs.raw == rhs.raw }

    /// The native resolution, from the first (preferred) detailed timing.
    public var preferredResolution: (width: Int, height: Int)? {
        guard let timing = detailedTimings.first else { return nil }
        return (timing.horizontalActive, timing.verticalActive)
    }

    public enum VideoInterface: UInt8, Sendable, CaseIterable {
        case undefined = 0
        case dvi = 1
        case hdmiA = 2
        case hdmiB = 3
        case mddi = 4
        case displayPort = 5

        public var name: String {
            switch self {
            case .undefined: return "undefined"
            case .dvi: return "DVI"
            case .hdmiA: return "HDMI-a"
            case .hdmiB: return "HDMI-b"
            case .mddi: return "MDDI"
            case .displayPort: return "DisplayPort"
            }
        }
    }

    /// A detailed timing descriptor: one exact mode the panel supports.
    public struct DetailedTiming: Sendable, Equatable {
        /// Dot clock in kHz.
        public let pixelClockKHz: Int
        public let horizontalActive: Int
        public let horizontalBlanking: Int
        public let verticalActive: Int
        public let verticalBlanking: Int
        public let horizontalSyncOffset: Int
        public let horizontalSyncPulseWidth: Int
        public let verticalSyncOffset: Int
        public let verticalSyncPulseWidth: Int
        public let horizontalImageSizeMillimetres: Int
        public let verticalImageSizeMillimetres: Int
        public let isInterlaced: Bool

        /// Vertical refresh in Hz, derived from the clock and total line counts.
        public var refreshRate: Double {
            let horizontalTotal = horizontalActive + horizontalBlanking
            let verticalTotal = verticalActive + verticalBlanking
            guard horizontalTotal > 0, verticalTotal > 0 else { return 0 }
            let rate = Double(pixelClockKHz) * 1000 / Double(horizontalTotal * verticalTotal)
            return isInterlaced ? rate * 2 : rate
        }

        public var description: String {
            String(
                format: "%dx%d%@ @ %.2f Hz (%.3f MHz)", horizontalActive, verticalActive,
                isInterlaced ? "i" : "", refreshRate, Double(pixelClockKHz) / 1000)
        }
    }

    /// A standard timing: a resolution and refresh rate in compressed form.
    public struct StandardTiming: Sendable, Equatable {
        public let horizontalActive: Int
        public let aspectRatio: AspectRatio
        public let refreshRate: Int

        public var verticalActive: Int {
            switch aspectRatio {
            case .ratio16x10: return horizontalActive * 10 / 16
            case .ratio4x3: return horizontalActive * 3 / 4
            case .ratio5x4: return horizontalActive * 4 / 5
            case .ratio16x9: return horizontalActive * 9 / 16
            }
        }

        public enum AspectRatio: UInt8, Sendable {
            case ratio16x10 = 0
            case ratio4x3 = 1
            case ratio5x4 = 2
            case ratio16x9 = 3

            public var name: String {
                switch self {
                case .ratio16x10: return "16:10"
                case .ratio4x3: return "4:3"
                case .ratio5x4: return "5:4"
                case .ratio16x9: return "16:9"
                }
            }
        }

        public var description: String {
            "\(horizontalActive)x\(verticalActive) @ \(refreshRate) Hz"
        }
    }

    /// One of the fixed VESA timings in the established-timings bitmap.
    public struct EstablishedTiming: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let refreshRate: Int
        public var description: String { "\(width)x\(height) @ \(refreshRate) Hz" }
    }

    /// The 0xFD monitor range descriptor.
    public struct RangeLimits: Sendable, Equatable {
        public let minimumVerticalHz: Int
        public let maximumVerticalHz: Int
        public let minimumHorizontalKHz: Int
        public let maximumHorizontalKHz: Int
        /// Maximum dot clock in MHz, when the descriptor carries one.
        public let maximumPixelClockMHz: Int?

        public var description: String {
            var text =
                "\(minimumVerticalHz)-\(maximumVerticalHz) Hz, "
                + "\(minimumHorizontalKHz)-\(maximumHorizontalKHz) kHz"
            if let clock = maximumPixelClockMHz { text += ", up to \(clock) MHz" }
            return text
        }
    }
}
