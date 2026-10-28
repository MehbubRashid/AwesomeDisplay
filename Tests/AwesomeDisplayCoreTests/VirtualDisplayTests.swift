import CoreGraphics
import XCTest

@testable import AwesomeDisplayCore

/// The arithmetic behind virtual displays and HiDPI.
///
/// These are the calculations that decide whether macOS gives a display a 2x
/// backing store at all, so getting them wrong produces a display that looks
/// fine and simply is not HiDPI.
final class VirtualDisplayTests: XCTestCase {

    // MARK: Backing store

    func testHiDPIDoublesTheBackingStore() throws {
        var specification = VirtualDisplay.Specification(
            resolutions: [.init(width: 1920, height: 1080)], hiDPI: true)
        var backing = try VirtualDisplay.backingSize(for: specification)
        XCTAssertEqual(backing.width, 3840)
        XCTAssertEqual(backing.height, 2160)

        specification.hiDPI = false
        backing = try VirtualDisplay.backingSize(for: specification)
        XCTAssertEqual(backing.width, 1920)
        XCTAssertEqual(backing.height, 1080)
    }

    func testBackingStoreCoversTheLargestModeInEachAxis() throws {
        // A tall mode and a wide mode together need a backing store big enough
        // for both, taken axis by axis rather than from one mode.
        let specification = VirtualDisplay.Specification(
            resolutions: [.init(width: 3440, height: 1440), .init(width: 1600, height: 2560)],
            hiDPI: false)
        let backing = try VirtualDisplay.backingSize(for: specification)
        XCTAssertEqual(backing.width, 3440)
        XCTAssertEqual(backing.height, 2560)
    }

    func testRejectsABackingStorePastTheLimit() {
        // 4096 doubled is 8192, which is exactly the cap and must be allowed.
        let atLimit = VirtualDisplay.Specification(
            resolutions: [.init(width: 4096, height: 2160)], hiDPI: true)
        XCTAssertNoThrow(try VirtualDisplay.backingSize(for: atLimit))

        let pastLimit = VirtualDisplay.Specification(
            resolutions: [.init(width: 4097, height: 2160)], hiDPI: true)
        XCTAssertThrowsError(try VirtualDisplay.backingSize(for: pastLimit)) { error in
            XCTAssertTrue("\(error)".contains("8192"), "the error should name the limit")
        }
    }

    func testAllow16KRaisesTheLimit() throws {
        var specification = VirtualDisplay.Specification(
            resolutions: [.init(width: 7680, height: 4320)], hiDPI: true)
        XCTAssertThrowsError(try VirtualDisplay.backingSize(for: specification))

        specification.allow16K = true
        let backing = try VirtualDisplay.backingSize(for: specification)
        XCTAssertEqual(backing.width, 15360)
        XCTAssertEqual(backing.height, 8640)
    }

    func testRejectsZeroSizedResolutions() {
        let specification = VirtualDisplay.Specification(
            resolutions: [.init(width: 0, height: 1080)], hiDPI: false)
        XCTAssertThrowsError(try VirtualDisplay.backingSize(for: specification))
    }

    // MARK: Physical size

    func testPhysicalSizeProducesTheRequestedDiagonal() {
        let size = VirtualDisplay.physicalSize(
            diagonalInches: 27, pixelWidth: 3840, pixelHeight: 2160)
        let diagonalMillimetres = (size.width * size.width + size.height * size.height).squareRoot()
        XCTAssertEqual(diagonalMillimetres / 25.4, 27, accuracy: 0.001)
    }

    func testPhysicalSizeKeepsTheAspectRatio() {
        let size = VirtualDisplay.physicalSize(
            diagonalInches: 34, pixelWidth: 3440, pixelHeight: 1440)
        XCTAssertEqual(size.width / size.height, 3440.0 / 1440.0, accuracy: 0.0001)
    }

    func testPhysicalSizeIsZeroForAZeroSizedDisplay() {
        let size = VirtualDisplay.physicalSize(diagonalInches: 27, pixelWidth: 0, pixelHeight: 0)
        XCTAssertEqual(size, .zero)
    }

    func testSmallerDiagonalMeansHigherDensity() {
        // This is the whole mechanism behind HiDPI on a virtual display:
        // the pixel count is fixed, so density is a function of the physical
        // size we claim.
        let large = VirtualDisplay.physicalSize(
            diagonalInches: 32, pixelWidth: 3840, pixelHeight: 2160)
        let small = VirtualDisplay.physicalSize(
            diagonalInches: 13, pixelWidth: 3840, pixelHeight: 2160)
        XCTAssertLessThan(small.width, large.width)
        XCTAssertEqual(3840 / (small.width / 25.4), 339, accuracy: 1, "13\" 4K is ~339 ppi")
    }

    // MARK: HiDPI pairing

    func testHiDPIResolutionIsHalfTheNativePixels() {
        let resolution = HiDPIEnabler.hiDPIResolution(forPixelWidth: 3440, pixelHeight: 1440)
        XCTAssertEqual(resolution.width, 1720)
        XCTAssertEqual(resolution.height, 720)
        // Doubling it back must land exactly on the panel.
        XCTAssertEqual(resolution.width * 2, 3440)
        XCTAssertEqual(resolution.height * 2, 1440)
    }

    func testOddPixelCountsRoundDown() {
        // Rounding up would ask the panel for a pixel it does not have.
        let resolution = HiDPIEnabler.hiDPIResolution(forPixelWidth: 2561, pixelHeight: 1441)
        XCTAssertEqual(resolution.width, 1280)
        XCTAssertEqual(resolution.height, 720)
        XCTAssertLessThanOrEqual(resolution.width * 2, 2561)
        XCTAssertLessThanOrEqual(resolution.height * 2, 1441)
    }

    // MARK: Override plists

    func testSuggestedScaleResolutionsStayWithinTheBackingLimit() {
        for (width, height) in [(3440, 1440), (3840, 2160), (5120, 2880), (1920, 1080)] {
            let display = Self.syntheticDisplay(pixelWidth: width, pixelHeight: height)
            for resolution in DisplayOverride.suggestedScaleResolutions(for: display) {
                XCTAssertLessThanOrEqual(resolution.width * 2, VirtualDisplay.maximumBackingSize)
                XCTAssertLessThanOrEqual(resolution.height * 2, VirtualDisplay.maximumBackingSize)
                XCTAssertGreaterThanOrEqual(resolution.width, 800, "too small to be usable")
            }
        }
    }

    func testOverridePlistEncodesPixelSizesBigEndian() throws {
        let display = Self.syntheticDisplay(pixelWidth: 3440, pixelHeight: 1440)
        let plist = DisplayOverride.plist(
            for: display, scaleResolutions: [.init(width: 1720, height: 720)])

        let entries = try XCTUnwrap(plist["scale-resolutions"] as? [Data])
        let bytes = [UInt8](try XCTUnwrap(entries.first))
        XCTAssertEqual(bytes.count, 16)
        // 1720 * 2 = 3440 = 0x0D70; 720 * 2 = 1440 = 0x05A0.
        XCTAssertEqual(Array(bytes[0..<4]), [0x00, 0x00, 0x0D, 0x70])
        XCTAssertEqual(Array(bytes[4..<8]), [0x00, 0x00, 0x05, 0xA0])
        XCTAssertEqual(Array(bytes[8..<12]), [0x00, 0x00, 0x00, 0x01], "the HiDPI marker")
    }

    func testOverridePlistSerialisesAsXML() throws {
        let display = Self.syntheticDisplay(pixelWidth: 3440, pixelHeight: 1440)
        let plist = DisplayOverride.plist(
            for: display, scaleResolutions: [.init(width: 1720, height: 720)])
        let data = try DisplayOverride.serialise(plist)

        let decoded = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(decoded["DisplayVendorID"] as? Int, 0x1E6D)
        XCTAssertEqual(decoded["DisplayProductID"] as? Int, 0x77A4)
    }

    func testOverridePathUsesLowercaseHex() {
        let display = Self.syntheticDisplay(pixelWidth: 3440, pixelHeight: 1440)
        let paths = DisplayOverride.path(for: display)
        XCTAssertTrue(paths.directory.hasSuffix("DisplayVendorID-1e6d"))
        XCTAssertTrue(paths.file.hasSuffix("DisplayProductID-77a4"))
    }

    // MARK: Helpers

    /// A `DisplayInfo` built from nothing, for testing pure calculations.
    static func syntheticDisplay(pixelWidth: Int, pixelHeight: Int) -> DisplayInfo {
        DisplayInfo(
            id: 1, uuid: nil, name: "Test Display", vendorID: 0x1E6D, productID: 0x77A4,
            serialNumber: 1, isBuiltin: false, isMain: true, isActive: true, isOnline: true,
            isAsleep: false, isVirtual: false, isAirPlay: false,
            bounds: CGRect(x: 0, y: 0, width: Double(pixelWidth), height: Double(pixelHeight)),
            pixelSize: CGSize(width: Double(pixelWidth), height: Double(pixelHeight)),
            physicalSize: CGSize(width: 800, height: 334), rotation: 0, isMirrored: false,
            mirrorsDisplay: nil, hasScaledResolutions: false, supportsHDR: false,
            isHDREnabled: false, weekOfManufacture: 2, yearOfManufacture: 2024)
    }
}
