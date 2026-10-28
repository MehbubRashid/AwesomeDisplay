import XCTest

@testable import AwesomeDisplayCore

/// MCCS capability-string parsing.
///
/// The strings below are the shapes real monitors send, including the awkward
/// ones: nested value lists, unknown top-level keys, and truncated output from
/// a panel that stopped answering mid-string.
final class MCCSCapabilitiesTests: XCTestCase {

    func testParsesATypicalString() {
        let raw = """
            (prot(monitor)type(LCD)model(34WQ75)cmds(01 02 03 07 0C E3 F3)\
            vcp(02 04 05 08 10 12 14(01 05 08 0B) 16 18 1A 52 60(0F 11 1B) \
            6C 6E 70 AC AE B2 B6 C0 C6 C8 C9 D6(01 04) DF)mccs_ver(2.1))
            """
        let capabilities = MCCSCapabilities.parse(raw)

        XCTAssertEqual(capabilities.protocolClass, "monitor")
        XCTAssertEqual(capabilities.type, "LCD")
        XCTAssertEqual(capabilities.model, "34WQ75")
        XCTAssertEqual(capabilities.mccsVersion, "2.1")
        XCTAssertFalse(capabilities.isEmpty)
    }

    func testParsesTheCommandList() {
        let capabilities = MCCSCapabilities.parse("(cmds(01 02 03 07 0C E3 F3))")
        XCTAssertEqual(capabilities.commands, [0x01, 0x02, 0x03, 0x07, 0x0C, 0xE3, 0xF3])
    }

    func testParsesControlsWithAndWithoutValueLists() {
        let capabilities = MCCSCapabilities.parse(
            "(vcp(10 12 60(0F 11 1B) D6(01 04) DF))")

        XCTAssertTrue(capabilities.supports(.luminance))
        XCTAssertTrue(capabilities.supports(.contrast))
        XCTAssertTrue(capabilities.supports(.inputSource))
        XCTAssertFalse(capabilities.supports(.audioSpeakerVolume))

        // A control with no list has no enumerated values, not "unsupported".
        XCTAssertEqual(capabilities.values(for: 0x10), [])
        XCTAssertEqual(capabilities.values(for: 0x60), [0x0F, 0x11, 0x1B])
        XCTAssertEqual(capabilities.values(for: 0xD6), [0x01, 0x04])
    }

    func testDecodesInputSources() {
        let capabilities = MCCSCapabilities.parse("(vcp(60(0F 11 12 1B)))")
        XCTAssertEqual(
            capabilities.inputSources, [.displayPort1, .hdmi1, .hdmi2, .usbC])
    }

    func testSeparatesKnownFromUnknownControls() {
        let capabilities = MCCSCapabilities.parse("(vcp(10 12 60 FF E1))")
        XCTAssertEqual(
            Set(capabilities.knownControls.map(\.code)), [0x10, 0x12, 0x60])
        XCTAssertEqual(capabilities.unknownControlCodes, [0xE1, 0xFF])
    }

    func testKeepsUnrecognisedTopLevelKeys() {
        let capabilities = MCCSCapabilities.parse(
            "(prot(monitor)asset_eep(40)mswhql(1)vcp(10))")
        XCTAssertEqual(capabilities.other["asset_eep"], "40")
        XCTAssertEqual(capabilities.other["mswhql"], "1")
        XCTAssertNil(capabilities.other["prot"], "interpreted keys must not be duplicated")
    }

    func testToleratesATruncatedString() {
        // A monitor that stops answering mid-capability-string leaves an
        // unbalanced parenthesis. Everything up to that point is still useful.
        let capabilities = MCCSCapabilities.parse("(prot(monitor)type(LCD)vcp(10 12 60")
        XCTAssertEqual(capabilities.protocolClass, "monitor")
        XCTAssertEqual(capabilities.type, "LCD")
    }

    func testToleratesRubbish() {
        let capabilities = MCCSCapabilities.parse("not a capability string at all")
        XCTAssertTrue(capabilities.isEmpty)
        XCTAssertNil(capabilities.model)
    }

    func testToleratesAnEmptyString() {
        let capabilities = MCCSCapabilities.parse("")
        XCTAssertTrue(capabilities.isEmpty)
    }

    func testHandlesWhitespaceAndNewlines() {
        let capabilities = MCCSCapabilities.parse(
            """
            ( prot(monitor)
              vcp(10 12
                  60(0F 11) ) )
            """)
        XCTAssertTrue(capabilities.supports(.luminance))
        XCTAssertEqual(capabilities.values(for: 0x60), [0x0F, 0x11])
    }

    func testRawStringIsPreservedExactly() {
        let raw = "(prot(monitor)vcp(10))"
        XCTAssertEqual(MCCSCapabilities.parse(raw).raw, raw)
    }

    // MARK: VCP lookup

    func testControlLookupAcceptsNamesAndCodes() {
        XCTAssertEqual(VCP.named("brightness")?.code, 0x10)
        XCTAssertEqual(VCP.named("BRIGHTNESS")?.code, 0x10)
        XCTAssertEqual(VCP.named("0x10")?.code, 0x10)
        XCTAssertEqual(VCP.named("input")?.code, 0x60)
        XCTAssertNil(VCP.named("not-a-control"))
    }

    func testUnknownCodesGetAHexName() {
        XCTAssertEqual(VCP.named(code: 0xE1).name, "0xE1")
        XCTAssertEqual(VCP.named(code: 0x10).name, "brightness")
    }

    func testInputSourceLookupAcceptsNamesAndCodes() {
        XCTAssertEqual(InputSource.named("hdmi-1"), .hdmi1)
        XCTAssertEqual(InputSource.named("usb-c"), .usbC)
        XCTAssertEqual(InputSource.named("0x0F"), .displayPort1)
        XCTAssertNil(InputSource.named("scart"))
    }

    func testHardPowerOffIsFlaggedAsRisky() {
        XCTAssertTrue(PowerMode.hardOff.mayNeedPhysicalWake)
        XCTAssertFalse(PowerMode.standby.mayNeedPhysicalWake)
        XCTAssertFalse(PowerMode.off.mayNeedPhysicalWake)
    }
}
