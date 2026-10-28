import XCTest

@testable import AwesomeDisplayCore

/// EDID parsing, against a real blob.
///
/// The fixture is the actual EDID read off an LG 34WQ75 over I²C, so every
/// expected value below was independently confirmed through CoreGraphics
/// (`CGDisplayVendorNumber` and friends) rather than produced by this parser.
final class EDIDParserTests: XCTestCase {

    /// LG ULTRAWIDE 34WQ75, 3440x1440, read via `IOAVServiceCopyEDID`.
    static let lgUltrawideHex = """
        00ffffffffffff001e6da4774142030002220104b5502278fedc45ac524f9f25\
        0f5054210800d1c061400101010101010101010101017d7d70b0d0a029503820\
        3a00204e3100001a000000fd003b3c1e5a21000a202020202020000000fc004c\
        4720554c545241574944450a000000ff003430324e54484d36393536390a014f\
        02031f7123090707830100004410040301e2006ae305c000e606050153535d00\
        0000000000000000000000000000000000000000000000000000000000000000\
        0000000000000000000000000000000000000000000000000000000000000000\
        0000000000000000000000000000000000000000000000000000000000000068
        """

    static func data(fromHex hex: String) -> Data {
        let cleaned = hex.filter { $0.isHexDigit }
        var bytes: [UInt8] = []
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            bytes.append(UInt8(cleaned[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }

    var lgEDID: EDID {
        get throws { try EDIDParser.parse(Self.data(fromHex: Self.lgUltrawideHex)) }
    }

    // MARK: Identity

    func testParsesManufacturerAndProduct() throws {
        let edid = try lgEDID
        // CGDisplayVendorNumber reported 0x1E6D for this panel, which decodes
        // to the three-letter PnP code GSM (LG Electronics).
        XCTAssertEqual(edid.manufacturerID, "GSM")
        XCTAssertEqual(edid.productCode, 0x77A4)
        XCTAssertEqual(edid.serialNumber, 213_569)
        XCTAssertEqual(edid.serialText, "402NTHM69569")
        XCTAssertEqual(edid.monitorName, "LG ULTRAWIDE")
        XCTAssertEqual(edid.displayName, "LG ULTRAWIDE")
    }

    func testParsesManufactureDateAndVersion() throws {
        let edid = try lgEDID
        XCTAssertEqual(edid.weekOfManufacture, 2)
        XCTAssertEqual(edid.yearOfManufacture, 2024)
        XCTAssertEqual(edid.version.major, 1)
        XCTAssertEqual(edid.version.minor, 4)
    }

    func testParsesDigitalInterface() throws {
        let edid = try lgEDID
        XCTAssertTrue(edid.isDigital)
        XCTAssertEqual(edid.videoInterface, .displayPort)
        XCTAssertEqual(edid.bitDepth, 10)
    }

    // MARK: Geometry

    func testPrefersTheDetailedTimingImageSize() throws {
        let edid = try lgEDID
        // The centimetre fields round to 80x34; the detailed timing carries
        // 800x334 mm, which is finer and is what should win.
        XCTAssertEqual(edid.widthCentimetres, 80)
        XCTAssertEqual(edid.heightCentimetres, 34)
        XCTAssertEqual(edid.physicalSizeMillimetres.width, 800)
        XCTAssertEqual(edid.physicalSizeMillimetres.height, 334)
        XCTAssertEqual(try XCTUnwrap(edid.diagonalInches), 34.1, accuracy: 0.1)
    }

    func testParsesThePreferredTiming() throws {
        let edid = try lgEDID
        let timing = try XCTUnwrap(edid.detailedTimings.first)
        XCTAssertEqual(timing.horizontalActive, 3440)
        XCTAssertEqual(timing.verticalActive, 1440)
        XCTAssertEqual(timing.pixelClockKHz, 321_250)
        XCTAssertEqual(timing.refreshRate, 60, accuracy: 0.05)
        XCTAssertFalse(timing.isInterlaced)

        let resolution = try XCTUnwrap(edid.preferredResolution)
        XCTAssertEqual(resolution.width, 3440)
        XCTAssertEqual(resolution.height, 1440)
    }

    func testParsesRangeLimits() throws {
        let limits = try XCTUnwrap(try lgEDID.rangeLimits)
        XCTAssertEqual(limits.minimumVerticalHz, 59)
        XCTAssertEqual(limits.maximumVerticalHz, 60)
        XCTAssertEqual(limits.minimumHorizontalKHz, 30)
        XCTAssertEqual(limits.maximumHorizontalKHz, 90)
        XCTAssertEqual(limits.maximumPixelClockMHz, 330)
    }

    func testParsesStandardAndEstablishedTimings() throws {
        let edid = try lgEDID
        XCTAssertTrue(
            edid.standardTimings.contains { $0.horizontalActive == 1920 && $0.verticalActive == 1080 })
        XCTAssertTrue(
            edid.establishedTimings.contains { $0.width == 640 && $0.height == 480 })
        // 0x01 0x01 filler entries must not become timings.
        XCTAssertFalse(edid.standardTimings.contains { $0.horizontalActive == 256 })
    }

    // MARK: Validity

    func testChecksumsAreValid() throws {
        let edid = try lgEDID
        XCTAssertEqual(edid.extensionBlockCount, 1)
        XCTAssertEqual(edid.blockChecksumsValid.count, 2, "base block plus one CTA extension")
        XCTAssertTrue(edid.isValid)
    }

    func testDetectsACorruptedChecksum() throws {
        var bytes = [UInt8](Self.data(fromHex: Self.lgUltrawideHex))
        bytes[127] ^= 0xFF
        let edid = try EDIDParser.parse(Data(bytes))
        XCTAssertFalse(edid.isValid)
        XCTAssertFalse(edid.blockChecksumsValid[0])
        XCTAssertTrue(edid.blockChecksumsValid[1], "only the damaged block should fail")
    }

    func testFixingChecksumsRepairsEveryBlock() throws {
        var bytes = [UInt8](Self.data(fromHex: Self.lgUltrawideHex))
        bytes[127] ^= 0xFF
        bytes[255] ^= 0x0F

        let repaired = EDIDParser.fixingChecksums(Data(bytes))
        XCTAssertTrue(try EDIDParser.parse(repaired).isValid)
        // Only the checksum bytes may change.
        XCTAssertEqual(Array(repaired)[0..<127], bytes[0..<127])
    }

    func testEditingThenFixingProducesAValidEDID() throws {
        var bytes = [UInt8](Self.data(fromHex: Self.lgUltrawideHex))
        // Change the product code, the kind of edit a custom EDID makes.
        bytes[10] = 0xCD
        bytes[11] = 0xAB

        let repaired = EDIDParser.fixingChecksums(Data(bytes))
        let edid = try EDIDParser.parse(repaired)
        XCTAssertEqual(edid.productCode, 0xABCD)
        XCTAssertTrue(edid.isValid)
    }

    // MARK: Rejection

    func testRejectsAShortBlob() {
        XCTAssertThrowsError(try EDIDParser.parse(Data(repeating: 0, count: 64))) { error in
            guard case EDIDError.tooShort = error else {
                return XCTFail("expected tooShort, got \(error)")
            }
        }
    }

    func testRejectsABadHeader() {
        var bytes = [UInt8](Self.data(fromHex: Self.lgUltrawideHex))
        bytes[0] = 0xFF
        XCTAssertThrowsError(try EDIDParser.parse(Data(bytes))) { error in
            guard case EDIDError.badHeader = error else {
                return XCTFail("expected badHeader, got \(error)")
            }
        }
    }

    // MARK: Manufacturer code round-trip

    func testVendorNumberDecodesToTheManufacturerCode() {
        // The packed form CoreGraphics reports and the three letters in the
        // EDID are the same field, so these must agree.
        XCTAssertEqual(AVServiceLocator.manufacturerCode(fromVendorNumber: 0x1E6D), "GSM")
        XCTAssertEqual(AVServiceLocator.manufacturerCode(fromVendorNumber: 0x0610), "APP")
        XCTAssertEqual(AVServiceLocator.manufacturerCode(fromVendorNumber: 0x4C2D), "SAM")
    }
}
