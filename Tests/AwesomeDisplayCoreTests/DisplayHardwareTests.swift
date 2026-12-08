import XCTest

@testable import AwesomeDisplayCore

/// Telling a monitor that is off from one that is unplugged.
///
/// Reading the registry needs real hardware, so these cover the parts that
/// decide things: the identity in a pipe's attributes, and when a run of
/// readings adds up to an unplug.
final class DisplayHardwareTests: XCTestCase {
    private typealias Identity = DisplayHardware.Identity
    private typealias UnplugWatch = DisplayHardware.UnplugWatch

    /// The LG UltraWide this was worked out on, as CoreGraphics reports it.
    private let lg = Identity(vendorID: 0x1E6D, productID: 0x77A4, serialNumber: 213_569)
    private let other = Identity(vendorID: 0x10AC, productID: 0xA0C4, serialNumber: 0x4C4D_3031)

    // MARK: Identity

    func testReadsTheEDIDNumbersFromDisplayAttributes() {
        // Trimmed from that LG's registry entry, read while it was turned off.
        let attributes: [String: Any] = [
            "ProductAttributes": [
                "ManufacturerID": "GSM",
                "LegacyManufacturerID": 7789,
                "ProductID": 30628,
                "SerialNumber": 213_569,
                "ProductName": "LG ULTRAWIDE",
            ] as [String: Any],
            "SupportsStandby": true,
        ]
        XCTAssertEqual(DisplayHardware.identity(fromDisplayAttributes: attributes), lg)
    }

    func testFallsBackToTheManufacturerCode() {
        let attributes: [String: Any] = [
            "ProductAttributes": [
                "ManufacturerID": "GSM", "ProductID": 30628, "SerialNumber": 213_569,
            ] as [String: Any]
        ]
        XCTAssertEqual(DisplayHardware.identity(fromDisplayAttributes: attributes), lg)
    }

    func testManufacturerCodeIsTheReverseOfTheVendorNumber() {
        XCTAssertEqual(DisplayHardware.vendorNumber(fromManufacturerCode: "GSM"), 0x1E6D)
        XCTAssertEqual(AVServiceLocator.manufacturerCode(fromVendorNumber: 0x1E6D), "GSM")
        XCTAssertEqual(DisplayHardware.vendorNumber(fromManufacturerCode: "DEL"), 0x10AC)
        XCTAssertNil(DisplayHardware.vendorNumber(fromManufacturerCode: "G5M"))
        XCTAssertNil(DisplayHardware.vendorNumber(fromManufacturerCode: "GSMX"))
    }

    func testAttributesWithoutProductAttributesStillMeanAMonitor() {
        let unnamed = DisplayHardware.identity(fromDisplayAttributes: ["SupportsStandby": true])
        XCTAssertTrue(unnamed.matches(lg))
    }

    func testSerialNumbersOnlyCountWhenBothSidesHaveOne() {
        XCTAssertTrue(Identity(vendorID: 0x1E6D, productID: 0x77A4, serialNumber: 0).matches(lg))
        XCTAssertFalse(Identity(vendorID: 0x1E6D, productID: 0x77A4, serialNumber: 1).matches(lg))
        XCTAssertFalse(
            Identity(vendorID: 0x1E6D, productID: 0x5B6E, serialNumber: 213_569).matches(lg))
    }

    // MARK: Unplug watch

    func testNothingToWatchWhenIOKitCannotSeeTheMonitor() {
        XCTAssertNil(UnplugWatch(turningOff: [lg], attached: nil), "an Intel Mac")
        XCTAssertNil(UnplugWatch(turningOff: [lg], attached: []))
        XCTAssertNil(UnplugWatch(turningOff: [lg], attached: [other]))
    }

    func testOnlyTheMonitorsBeingTurnedOffAreWatched() throws {
        let watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg, other]))
        XCTAssertEqual(watch.monitors, [lg])
    }

    /// The bug this exists for: turned off, the monitor left CoreGraphics'
    /// online list, and the mode took that for an unplug and undid itself.
    func testAMonitorThatIsOnlyOffIsNeverUnplugged() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        for _ in 0..<10 {
            XCTAssertFalse(watch.allUnplugged(attached: [lg]))
        }
    }

    func testAnUnplugIsConfirmedByReadingsInARow() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        for _ in 1..<UnplugWatch.readingsToConfirm {
            XCTAssertFalse(watch.allUnplugged(attached: []))
        }
        XCTAssertTrue(watch.allUnplugged(attached: []))
    }

    func testAMonitorThatComesBackStartsTheCountAgain() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        XCTAssertFalse(watch.allUnplugged(attached: []))
        XCTAssertFalse(watch.allUnplugged(attached: [lg]))
        XCTAssertFalse(watch.allUnplugged(attached: []))
        XCTAssertTrue(watch.allUnplugged(attached: []))
    }

    func testAReadingThatCannotTellIsNotAMiss() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        XCTAssertFalse(watch.allUnplugged(attached: []))
        XCTAssertFalse(watch.allUnplugged(attached: nil))
        XCTAssertFalse(watch.allUnplugged(attached: []))
        XCTAssertTrue(watch.allUnplugged(attached: []))
    }

    func testOneOfTwoMonitorsUnpluggedIsNotAllOfThem() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg, other], attached: [lg, other]))
        XCTAssertFalse(watch.allUnplugged(attached: [other]))
        XCTAssertFalse(watch.allUnplugged(attached: [other]))
        XCTAssertFalse(watch.allUnplugged(attached: []))
        XCTAssertTrue(watch.allUnplugged(attached: []))
    }
}
