import CoreGraphics
import XCTest

@testable import AwesomeDisplayCore

/// Availability tests for the private APIs everything else rests on.
///
/// These are deliberately assertions rather than diagnostics: if a macOS update
/// removes one of these symbols, the matching feature is dead and the test
/// suite should say so loudly rather than let the failure surface as a silent
/// no-op at runtime.
final class SymbolAvailabilityTests: XCTestCase {
    func testDoctorFindsEverySkyLightSymbol() {
        let missing = SkyLight.probes.filter { !$0.isAvailable }
        XCTAssertTrue(
            missing.isEmpty,
            "SkyLight no longer exports: \(missing.map(\.name).joined(separator: ", "))")
    }

    func testIOAVServiceIsAvailable() {
        XCTAssertTrue(
            IOAVService.isAvailable,
            "DDC/CI is impossible without IOAVService; probes: "
                + IOAVService.probes.map { "\($0.name)=\($0.isAvailable)" }.joined(separator: " "))
    }

    func testDisplayServicesIsAvailable() {
        let missing = DisplayServices.probes.filter { !$0.isAvailable }
        XCTAssertTrue(
            missing.isEmpty,
            "DisplayServices no longer exports: \(missing.map(\.name).joined(separator: ", "))")
    }

    func testVirtualDisplayClassesArePresent() {
        XCTAssertTrue(
            VirtualDisplayManager.isSupported,
            "the CGVirtualDisplay class family is gone from this macOS build")
    }

    func testMissingSymbolResolvesToNilRatherThanCrashing() {
        let bogus = PrivateSymbol<@convention(c) () -> Void>(
            "AwesomeDisplayDefinitelyNotASymbol", in: .skyLight)
        XCTAssertFalse(bogus.isAvailable)
        XCTAssertThrowsError(try bogus.require())
    }

    func testDoctorReportCoversEveryGroup() {
        let report = Doctor.run()
        XCTAssertFalse(report.groups.isEmpty)
        XCTAssertEqual(report.totalProbes, report.groups.reduce(0) { $0 + $1.probes.count })
        XCTAssertGreaterThan(report.availableProbes, 0)
    }
}
