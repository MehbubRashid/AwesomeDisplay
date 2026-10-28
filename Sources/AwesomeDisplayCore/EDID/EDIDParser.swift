import Foundation

/// Decodes raw EDID bytes into `EDID`.
///
/// Field offsets follow VESA E-EDID 1.4. The parser is deliberately lenient
/// about everything except the header and length: real monitors ship EDIDs with
/// bad checksums and reserved bits set, and refusing to read those would make
/// the tool less useful than the panel it is describing. `EDID.isValid`
/// reports checksum state so callers can decide for themselves.
public enum EDIDParser {
    public static let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    public static func parse(_ data: Data) throws -> EDID {
        let bytes = [UInt8](data)
        guard bytes.count >= EDID.blockSize else {
            throw EDIDError.tooShort(bytes: bytes.count)
        }
        guard Array(bytes[0..<8]) == header else { throw EDIDError.badHeader }

        // Manufacturer ID: three 5-bit letters packed big-endian into two
        // bytes, where 1 = 'A'.
        let packed = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])
        let manufacturerID = String(
            [
                letter(from: (packed >> 10) & 0x1F),
                letter(from: (packed >> 5) & 0x1F),
                letter(from: packed & 0x1F),
            ])

        let productCode = UInt16(bytes[10]) | (UInt16(bytes[11]) << 8)
        let serialNumber =
            UInt32(bytes[12]) | (UInt32(bytes[13]) << 8) | (UInt32(bytes[14]) << 16)
            | (UInt32(bytes[15]) << 24)

        // Week 0 means unspecified; week 255 means the year field is a model
        // year rather than a manufacture year.
        let weekByte = Int(bytes[16])
        let week = (weekByte == 0 || weekByte == 0xFF) ? nil : weekByte
        let year = 1990 + Int(bytes[17])

        let version = (major: Int(bytes[18]), minor: Int(bytes[19]))

        let videoInput = bytes[20]
        let isDigital = videoInput & 0x80 != 0
        var bitDepth: Int?
        var videoInterface: EDID.VideoInterface?
        if isDigital, version.major > 1 || version.minor >= 4 {
            let depthCode = (videoInput >> 4) & 0x07
            // 0 is "undefined" and 7 is reserved.
            if depthCode > 0, depthCode < 7 { bitDepth = 4 + Int(depthCode) * 2 }
            videoInterface = EDID.VideoInterface(rawValue: videoInput & 0x0F)
        }

        // Gamma 0xFF means "stored in a descriptor instead".
        let gammaByte = bytes[23]
        let gamma = gammaByte == 0xFF ? nil : (Double(gammaByte) + 100) / 100

        let features = bytes[24]

        var monitorName: String?
        var serialText: String?
        var unspecifiedText: [String] = []
        var rangeLimits: EDID.RangeLimits?
        var detailedTimings: [EDID.DetailedTiming] = []

        for index in 0..<4 {
            let start = 54 + index * 18
            let descriptor = Array(bytes[start..<(start + 18)])

            // A descriptor beginning 00 00 is a monitor descriptor; anything
            // else is a detailed timing whose first two bytes are its clock.
            guard descriptor[0] == 0, descriptor[1] == 0 else {
                if let timing = parseDetailedTiming(descriptor) { detailedTimings.append(timing) }
                continue
            }

            switch descriptor[3] {
            case 0xFC: monitorName = text(from: descriptor)
            case 0xFF: serialText = text(from: descriptor)
            case 0xFE:
                if let value = text(from: descriptor), !value.isEmpty {
                    unspecifiedText.append(value)
                }
            case 0xFD: rangeLimits = parseRangeLimits(descriptor)
            default: break
            }
        }

        let extensionBlockCount = Int(bytes[126])

        var checksums: [Bool] = []
        var offset = 0
        while offset + EDID.blockSize <= bytes.count {
            let block = bytes[offset..<(offset + EDID.blockSize)]
            checksums.append(block.reduce(UInt8(0), &+) == 0)
            offset += EDID.blockSize
        }

        return EDID(
            raw: data,
            manufacturerID: manufacturerID,
            productCode: productCode,
            serialNumber: serialNumber,
            weekOfManufacture: week,
            yearOfManufacture: year,
            version: version,
            isDigital: isDigital,
            bitDepth: bitDepth,
            videoInterface: videoInterface,
            widthCentimetres: Int(bytes[21]),
            heightCentimetres: Int(bytes[22]),
            gamma: gamma,
            supportsStandby: features & 0x80 != 0,
            supportsSuspend: features & 0x40 != 0,
            supportsLowPower: features & 0x20 != 0,
            isSRGBDefault: features & 0x04 != 0,
            hasPreferredTiming: features & 0x02 != 0,
            supportsContinuousFrequency: features & 0x01 != 0,
            monitorName: monitorName,
            serialText: serialText,
            unspecifiedText: unspecifiedText,
            rangeLimits: rangeLimits,
            detailedTimings: detailedTimings,
            standardTimings: parseStandardTimings(bytes),
            establishedTimings: parseEstablishedTimings(bytes),
            extensionBlockCount: extensionBlockCount,
            blockChecksumsValid: checksums)
    }

    // MARK: Pieces

    private static func letter(from value: UInt16) -> Character {
        guard value >= 1, value <= 26 else { return "?" }
        return Character(UnicodeScalar(UInt8(value) + 64))
    }

    /// Descriptor text is ASCII in bytes 5...17, terminated by 0x0A and padded
    /// with spaces.
    private static func text(from descriptor: [UInt8]) -> String? {
        var characters: [Character] = []
        for byte in descriptor[5..<18] {
            if byte == 0x0A { break }
            guard byte >= 0x20, byte < 0x7F else { continue }
            characters.append(Character(UnicodeScalar(byte)))
        }
        let value = String(characters).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static func parseDetailedTiming(_ d: [UInt8]) -> EDID.DetailedTiming? {
        let pixelClock = (Int(d[1]) << 8 | Int(d[0])) * 10
        guard pixelClock > 0 else { return nil }

        let horizontalActive = Int(d[2]) | (Int(d[4] >> 4) << 8)
        let horizontalBlanking = Int(d[3]) | (Int(d[4] & 0x0F) << 8)
        let verticalActive = Int(d[5]) | (Int(d[7] >> 4) << 8)
        let verticalBlanking = Int(d[6]) | (Int(d[7] & 0x0F) << 8)

        // The sync fields pack their high bits into byte 11, two bits each.
        let horizontalSyncOffset = Int(d[8]) | (Int((d[11] >> 6) & 0x03) << 8)
        let horizontalSyncPulse = Int(d[9]) | (Int((d[11] >> 4) & 0x03) << 8)
        let verticalSyncOffset = Int(d[10] >> 4) | (Int((d[11] >> 2) & 0x03) << 4)
        let verticalSyncPulse = Int(d[10] & 0x0F) | (Int(d[11] & 0x03) << 4)

        let horizontalSize = Int(d[12]) | (Int(d[14] >> 4) << 8)
        let verticalSize = Int(d[13]) | (Int(d[14] & 0x0F) << 8)

        return EDID.DetailedTiming(
            pixelClockKHz: pixelClock,
            horizontalActive: horizontalActive,
            horizontalBlanking: horizontalBlanking,
            verticalActive: verticalActive,
            verticalBlanking: verticalBlanking,
            horizontalSyncOffset: horizontalSyncOffset,
            horizontalSyncPulseWidth: horizontalSyncPulse,
            verticalSyncOffset: verticalSyncOffset,
            verticalSyncPulseWidth: verticalSyncPulse,
            horizontalImageSizeMillimetres: horizontalSize,
            verticalImageSizeMillimetres: verticalSize,
            isInterlaced: d[17] & 0x80 != 0)
    }

    private static func parseRangeLimits(_ d: [UInt8]) -> EDID.RangeLimits {
        // EDID 1.4 adds offset bits in byte 4 that extend the ranges past 255.
        let verticalOffset = (d[4] & 0x03) == 0x03 ? 255 : 0
        let verticalMinOffset = (d[4] & 0x01) != 0 ? 255 : 0
        let horizontalOffset = (d[4] & 0x0C) == 0x0C ? 255 : 0
        let horizontalMinOffset = (d[4] & 0x04) != 0 ? 255 : 0

        // Byte 9 holds the maximum dot clock in 10 MHz units; 0xFF means the
        // field is unused.
        let clock = d[9] == 0xFF ? nil : Int(d[9]) * 10

        return EDID.RangeLimits(
            minimumVerticalHz: Int(d[5]) + verticalMinOffset,
            maximumVerticalHz: Int(d[6]) + verticalOffset,
            minimumHorizontalKHz: Int(d[7]) + horizontalMinOffset,
            maximumHorizontalKHz: Int(d[8]) + horizontalOffset,
            maximumPixelClockMHz: clock)
    }

    private static func parseStandardTimings(_ bytes: [UInt8]) -> [EDID.StandardTiming] {
        var timings: [EDID.StandardTiming] = []
        for index in 0..<8 {
            let offset = 38 + index * 2
            // 0x01 0x01 is the "unused" filler.
            guard bytes[offset] != 0x01 || bytes[offset + 1] != 0x01 else { continue }
            guard bytes[offset] >= 1 else { continue }
            let horizontal = (Int(bytes[offset]) + 31) * 8
            let descriptor = bytes[offset + 1]
            let ratio = EDID.StandardTiming.AspectRatio(rawValue: (descriptor >> 6) & 0x03)!
            timings.append(
                EDID.StandardTiming(
                    horizontalActive: horizontal,
                    aspectRatio: ratio,
                    refreshRate: Int(descriptor & 0x3F) + 60))
        }
        return timings
    }

    /// The fixed VESA modes in bytes 35...37, newest bit first.
    private static let establishedTimingTable:
        [(byte: Int, bit: UInt8, width: Int, height: Int, rate: Int)] = [
            (35, 0x80, 720, 400, 70), (35, 0x40, 720, 400, 88),
            (35, 0x20, 640, 480, 60), (35, 0x10, 640, 480, 67),
            (35, 0x08, 640, 480, 72), (35, 0x04, 640, 480, 75),
            (35, 0x02, 800, 600, 56), (35, 0x01, 800, 600, 60),
            (36, 0x80, 800, 600, 72), (36, 0x40, 800, 600, 75),
            (36, 0x20, 832, 624, 75), (36, 0x10, 1024, 768, 87),
            (36, 0x08, 1024, 768, 60), (36, 0x04, 1024, 768, 70),
            (36, 0x02, 1024, 768, 75), (36, 0x01, 1280, 1024, 75),
            (37, 0x80, 1152, 870, 75),
        ]

    private static func parseEstablishedTimings(_ bytes: [UInt8]) -> [EDID.EstablishedTiming] {
        establishedTimingTable.compactMap { entry in
            guard bytes[entry.byte] & entry.bit != 0 else { return nil }
            return EDID.EstablishedTiming(
                width: entry.width, height: entry.height, refreshRate: entry.rate)
        }
    }

    // MARK: Writing

    /// Recompute every 128-byte block's trailing checksum.
    ///
    /// Any edit to an EDID invalidates its checksum, and a display handed a
    /// bad one may ignore the whole blob. Call this after changing bytes.
    public static func fixingChecksums(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        var offset = 0
        while offset + EDID.blockSize <= bytes.count {
            let last = offset + EDID.blockSize - 1
            let sum = bytes[offset..<last].reduce(UInt8(0), &+)
            bytes[last] = UInt8((256 - Int(sum)) % 256)
            offset += EDID.blockSize
        }
        return Data(bytes)
    }
}
