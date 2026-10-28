import XCTest

@testable import AwesomeDisplayCore

/// Saved virtual displays: the definitions, not the connections.
///
/// Everything here runs with `enabled: false` so no actual screen is created.
/// That is the point of separating a definition from a connection — the
/// bookkeeping can be tested on its own.
final class VirtualDisplayDefinitionTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        // A fresh suite per test, so one test's saved displays cannot leak
        // into another's or into the real app's settings.
        suiteName = "pro.awesomedisplay.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func specification(
        _ name: String, width: Int = 1920, height: Int = 1080
    ) -> VirtualDisplay.Specification {
        VirtualDisplay.Specification(
            name: name, resolutions: [.init(width: width, height: height)],
            refreshRates: [60], hiDPI: true, diagonalInches: 24)
    }

    // MARK: Saving

    func testAddingSavesTheDefinition() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification("Dev"), enabled: false)

        XCTAssertEqual(manager.saved.count, 1)
        XCTAssertEqual(definition.name, "Dev")
        XCTAssertFalse(definition.isEnabled)
        XCTAssertFalse(manager.isConnected(id: definition.id))
    }

    func testDefinitionsSurviveANewManager() throws {
        let first = VirtualDisplayManager(store: defaults)
        try first.add(specification("Dev"), enabled: false)
        try first.add(specification("4K", width: 3840, height: 2160), enabled: false)

        // A second manager over the same storage is what a relaunch looks like.
        let second = VirtualDisplayManager(store: defaults)
        XCTAssertEqual(second.saved.map(\.name), ["Dev", "4K"])
        XCTAssertEqual(second.saved[1].specification.resolutions.first?.width, 3840)
    }

    func testEnabledStateIsPersisted() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification("Dev"), enabled: false)
        try manager.setEnabled(true, for: definition.id)

        let reloaded = VirtualDisplayManager(store: defaults)
        XCTAssertTrue(try XCTUnwrap(reloaded.definition(id: definition.id)).isEnabled)
    }

    func testRemovingForgetsIt() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification("Dev"), enabled: false)
        manager.remove(id: definition.id)

        XCTAssertTrue(manager.saved.isEmpty)
        XCTAssertTrue(VirtualDisplayManager(store: defaults).saved.isEmpty)
    }

    // MARK: Identity

    func testSerialIsAssignedAndStable() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification("Dev"), enabled: false)

        // macOS treats a different serial as a different display, which loses
        // the arrangement, so it must not be regenerated on every connect.
        XCTAssertGreaterThan(definition.specification.serialNumber, 1)
        try manager.setEnabled(true, for: definition.id)
        try manager.setEnabled(false, for: definition.id)
        XCTAssertEqual(
            manager.definition(id: definition.id)?.specification.serialNumber,
            definition.specification.serialNumber)
    }

    func testEachSavedDisplayGetsItsOwnIdentity() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let first = try manager.add(specification("One"), enabled: false)
        let second = try manager.add(specification("Two"), enabled: false)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(
            first.specification.serialNumber, second.specification.serialNumber)
    }

    func testAnExplicitSerialIsRespected() throws {
        var specification = specification("Fixed")
        specification.serialNumber = 4242
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification, enabled: false)
        XCTAssertEqual(definition.specification.serialNumber, 4242)
    }

    // MARK: Editing

    func testUpdatingChangesTheSavedSpecification() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let definition = try manager.add(specification("Dev"), enabled: false)
        try manager.update(
            id: definition.id, specification: specification("Dev", width: 2560, height: 1440))

        let saved = try XCTUnwrap(manager.definition(id: definition.id))
        XCTAssertEqual(saved.specification.resolutions.first?.width, 2560)
        XCTAssertEqual(VirtualDisplayManager(store: defaults).saved.count, 1)
    }

    // MARK: Presentation

    func testSummaryReadsAsAConfiguration() throws {
        let manager = VirtualDisplayManager(store: defaults)
        let hiDPI = try manager.add(specification("HiDPI"), enabled: false)
        XCTAssertEqual(hiDPI.summary, "1920×1080 @2x, 60 Hz")

        var native = specification("Native")
        native.hiDPI = false
        let plain = try manager.add(native, enabled: false)
        XCTAssertEqual(plain.summary, "1920×1080, 60 Hz")
    }

    func testSpecificationsRoundTripThroughJSON() throws {
        let original = specification("Round trip", width: 3440, height: 1440)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(VirtualDisplay.Specification.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}
