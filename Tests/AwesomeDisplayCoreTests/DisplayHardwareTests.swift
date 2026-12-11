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
    private typealias LeftOff = DisplayHardware.LeftOff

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
            XCTAssertEqual(watch.read(attached: [lg]), .unchanged)
        }
    }

    func testAnUnplugIsConfirmedByReadingsInARow() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        for _ in 1..<UnplugWatch.readingsToConfirm {
            XCTAssertEqual(watch.read(attached: []), .unchanged)
        }
        XCTAssertEqual(watch.read(attached: []), .unplugged)
    }

    func testAMonitorThatComesBackStartsTheCountAgain() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: [lg]), .cameBack)
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unplugged)
    }

    /// The LG's power blinking: gone for a reading, then back with no
    /// picture, which needs it turned on and off again. Said once.
    func testAMonitorBackFromABlinkIsReportedOnce() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        XCTAssertEqual(watch.read(attached: [lg]), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: [lg]), .cameBack)
        XCTAssertEqual(watch.read(attached: [lg]), .unchanged)
    }

    func testAReadingThatCannotTellIsNotAMiss() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg], attached: [lg]))
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: nil), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unplugged)
    }

    func testOneOfTwoMonitorsUnpluggedIsNotAllOfThem() throws {
        var watch = try XCTUnwrap(UnplugWatch(turningOff: [lg, other], attached: [lg, other]))
        XCTAssertEqual(watch.read(attached: [other]), .unchanged)
        XCTAssertEqual(watch.read(attached: [other]), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unchanged)
        XCTAssertEqual(watch.read(attached: []), .unplugged)
    }

    // MARK: Left off

    /// The bug this exists for: the LG's cable was pulled while it was off,
    /// so turning it back on did nothing, and plugged in again it stayed dark.
    func testAMonitorLeftOffIsTurnedOnOncePluggedInAgain() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: []), [], "still unplugged")
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [other]), [])
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg, other]), [3])
    }

    /// The usual case: turned back on with the lid open, it is listed online
    /// by the next reading and nothing more is tried.
    func testAMonitorSeenOnAgainIsLetGo() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1, 3], attached: [lg]), [])
        XCTAssertTrue(leftOff.isEmpty)
    }

    func testTriesStopUntilTheMonitorIsPluggedInAgain() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        for _ in 0..<LeftOff.triesPerPlugIn {
            XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [3])
        }
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [], "out of tries")
        for _ in 0..<UnplugWatch.readingsToConfirm {
            XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: []), [], "unplugged")
        }
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [3], "back")
        XCTAssertEqual(leftOff.displayIDs, [3], "kept until seen on")
    }

    /// The 261 tries of 2026-12-11: a monitor with no picture drops out for
    /// a second every ten or so, and each return counted as a new plug-in.
    func testDroppingOutForAMomentIsNotANewPlugIn() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        var tries = 0
        for _ in 0..<20 {
            tries += leftOff.displaysToTurnOn(online: [1], attached: [lg]).count
            tries += leftOff.displaysToTurnOn(online: [1], attached: [lg]).count
            tries += leftOff.displaysToTurnOn(online: [1], attached: []).count
        }
        XCTAssertEqual(tries, LeftOff.triesPerPlugIn)
    }

    func testMovingTheLidGivesFreshTries() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        for _ in 0..<LeftOff.triesPerPlugIn {
            _ = leftOff.displaysToTurnOn(online: [1], attached: [lg])
        }
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [])
        leftOff.resetTries()
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [3])
    }

    /// Live, the first try can land just as a monitor with no picture drops
    /// off for a moment; only a plug-in's last try is worth reporting.
    func testKnowsWhenAPlugInIsOutOfTries() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        for _ in 1..<LeftOff.triesPerPlugIn {
            XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [3])
            XCTAssertTrue(leftOff.hasTriesLeft(for: 3))
        }
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [3])
        XCTAssertFalse(leftOff.hasTriesLeft(for: 3))
        XCTAssertFalse(leftOff.hasTriesLeft(for: 9), "not waited for")
    }

    func testAReadingThatCannotTellTriesNothing() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: nil), [])
        XCTAssertEqual(leftOff.displayIDs, [3])
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1, 3], attached: nil), [])
        XCTAssertTrue(leftOff.isEmpty, "seen on, even without IOKit")
    }

    func testOnlyTheMonitorThatIsBackIsTried() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        leftOff.add(5, identity: other)
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [other]), [5])
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1, 5], attached: [lg, other]), [3])
        XCTAssertEqual(leftOff.displayIDs, [3])
    }

    /// Closing the lid again right after opening it turns the monitor off on
    /// purpose; that must not be undone on the next reading.
    func testAMonitorTurnedOffOnPurposeIsForgotten() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        leftOff.forget(3)
        XCTAssertTrue(leftOff.isEmpty)
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [1], attached: [lg]), [])
    }

    func testAddingAgainStartsOver() {
        var leftOff = LeftOff()
        leftOff.add(3, identity: lg)
        for _ in 0..<LeftOff.triesPerPlugIn {
            _ = leftOff.displaysToTurnOn(online: [], attached: [lg])
        }
        leftOff.add(3, identity: lg)
        XCTAssertEqual(leftOff.displayIDs, [3])
        XCTAssertEqual(leftOff.displaysToTurnOn(online: [], attached: [lg]), [3])
    }
}
