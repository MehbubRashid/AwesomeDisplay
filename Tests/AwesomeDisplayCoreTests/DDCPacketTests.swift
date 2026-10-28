import XCTest

@testable import AwesomeDisplayCore

/// The DDC/CI wire format.
///
/// These are the tests that matter most: framing errors here look like "the
/// monitor is broken" at runtime, and a monitor cannot tell you that you sent
/// it a bad checksum. Expected bytes are taken from the MCCS specification
/// rather than from our own implementation.
final class DDCPacketTests: XCTestCase {

    // MARK: Encoding

    func testSetBrightnessFrameMatchesTheSpecification() {
        // Set VCP 0x10 (luminance) to 50.
        let frame = DDCPacket.setVCP(code: 0x10, value: 50)

        // 0x84 = 0x80 | 4 payload bytes; 0x03 = Set VCP Feature.
        XCTAssertEqual(Array(frame.prefix(5)), [0x84, 0x03, 0x10, 0x00, 0x32])
        XCTAssertEqual(frame.count, 6)

        // The checksum folds in the two addresses that never go on the wire.
        var expected: UInt8 = 0x6E ^ 0x51
        for byte in frame.dropLast() { expected ^= byte }
        XCTAssertEqual(frame.last, expected)
    }

    func testGetVCPFrameMatchesTheSpecification() {
        let frame = DDCPacket.getVCP(code: 0x10)
        XCTAssertEqual(Array(frame.prefix(3)), [0x82, 0x01, 0x10])
        XCTAssertEqual(frame.count, 4)
    }

    func testCapabilitiesRequestCarriesABigEndianOffset() {
        let frame = DDCPacket.capabilitiesRequest(offset: 0x0120)
        XCTAssertEqual(Array(frame.prefix(4)), [0x83, 0xF3, 0x01, 0x20])
    }

    func testLengthByteTracksPayloadSize() {
        for size in 1...16 {
            let frame = DDCPacket.encode(payload: [UInt8](repeating: 0xAA, count: size))
            XCTAssertEqual(frame[0], 0x80 | UInt8(size), "wrong length byte for \(size) bytes")
            XCTAssertEqual(frame.count, size + 2, "frame should be payload + length + checksum")
        }
    }

    func testAlternateSourceAddressChangesOnlyTheChecksum() {
        let standard = DDCPacket.encode(payload: [0x01, 0x10])
        let alternate = DDCPacket.encode(payload: [0x01, 0x10], sourceAddress: 0x50)

        XCTAssertEqual(standard.dropLast(), alternate.dropLast())
        XCTAssertNotEqual(standard.last, alternate.last)
        XCTAssertEqual(standard.last! ^ alternate.last!, 0x51 ^ 0x50)
    }

    // MARK: Decoding

    /// A real Get VCP reply: brightness 75 of 100.
    private func brightnessReply(
        current: UInt16 = 75, maximum: UInt16 = 100, result: UInt8 = 0, code: UInt8 = 0x10,
        type: UInt8 = 0
    ) -> [UInt8] {
        var bytes: [UInt8] = [
            0x6E, 0x88, 0x02, result, code, type,
            UInt8(maximum >> 8), UInt8(maximum & 0xFF),
            UInt8(current >> 8), UInt8(current & 0xFF),
        ]
        bytes.append(DDCPacket.checksum(of: bytes, seed: DDCPacket.hostAddress))
        return bytes
    }

    func testDecodesAWellFormedReply() throws {
        let reply = try DDCPacket.decodeVCPReply(brightnessReply(), expecting: 0x10)
        XCTAssertEqual(reply.code, 0x10)
        XCTAssertEqual(reply.current, 75)
        XCTAssertEqual(reply.maximum, 100)
        XCTAssertFalse(reply.isSetOfValues)
        XCTAssertEqual(reply.fraction, 0.75, accuracy: 0.0001)
    }

    func testDecodesSixteenBitValues() throws {
        let reply = try DDCPacket.decodeVCPReply(
            brightnessReply(current: 0x1234, maximum: 0xFFFF), expecting: 0x10)
        XCTAssertEqual(reply.current, 0x1234)
        XCTAssertEqual(reply.maximum, 0xFFFF)
    }

    func testRejectsACorruptedChecksum() {
        var bytes = brightnessReply()
        bytes[bytes.count - 1] ^= 0xFF

        XCTAssertThrowsError(try DDCPacket.decodeVCPReply(bytes, expecting: 0x10)) { error in
            guard case DDCError.checksumMismatch = error else {
                return XCTFail("expected a checksum mismatch, got \(error)")
            }
        }
    }

    func testRejectsAReplyAboutADifferentControl() {
        // Asking about brightness and being told about contrast means a stale
        // reply is still buffered in the monitor.
        let bytes = brightnessReply(code: 0x12)
        XCTAssertThrowsError(try DDCPacket.decodeVCPReply(bytes, expecting: 0x10))
    }

    func testReportsAnUnsupportedControl() {
        // Result byte 1 is the monitor saying it does not implement the code.
        let bytes = brightnessReply(result: 1)
        XCTAssertThrowsError(try DDCPacket.decodeVCPReply(bytes, expecting: 0x10)) { error in
            guard case DDCError.unsupportedVCP(0x10) = error else {
                return XCTFail("expected unsupportedVCP, got \(error)")
            }
        }
    }

    func testRejectsAReplyWithTheWrongOpcode() {
        var bytes = brightnessReply()
        bytes[2] = 0xE3
        bytes[bytes.count - 1] = DDCPacket.checksum(
            of: Array(bytes.dropLast()), seed: DDCPacket.hostAddress)

        XCTAssertThrowsError(try DDCPacket.decodeVCPReply(bytes, expecting: 0x10)) { error in
            guard case DDCError.malformedReply(0xE3) = error else {
                return XCTFail("expected malformedReply, got \(error)")
            }
        }
    }

    func testRejectsAShortReply() {
        XCTAssertThrowsError(try DDCPacket.decodeVCPReply([0x6E, 0x88, 0x02]))
    }

    func testEnumeratedControlsAreFlagged() throws {
        let reply = try DDCPacket.decodeVCPReply(
            brightnessReply(current: 0x11, maximum: 0, code: 0x60, type: 1), expecting: 0x60)
        XCTAssertTrue(reply.isSetOfValues)
        XCTAssertEqual(InputSource(rawValue: reply.current), .hdmi1)
        // A zero maximum must not divide by zero.
        XCTAssertEqual(reply.fraction, 0)
    }

    // MARK: Null messages

    func testRecognisesTheNullMessage() {
        // 6E 80 BE is what a monitor sends when it parsed the request and has
        // nothing to say. This exact sequence came off a real LG panel.
        XCTAssertTrue(DDCPacket.isNullMessage([0x6E, 0x80, 0xBE]))
        XCTAssertTrue(
            DDCPacket.isNullMessage([0x6E, 0x80, 0xBE, 0x00, 0xE6, 0xD2, 0xD0, 0xA4, 0x0A, 0xF9, 0xAB]),
            "trailing buffer junk after the three-byte message must not hide it")
    }

    func testDoesNotMistakeARealReplyForANullMessage() {
        XCTAssertFalse(DDCPacket.isNullMessage(brightnessReply()))
        // Right shape, wrong checksum: not a null message.
        XCTAssertFalse(DDCPacket.isNullMessage([0x6E, 0x80, 0x00]))
    }

    func testNullMessageDecodesAsItsOwnError() {
        let bytes = [UInt8](repeating: 0, count: 11).enumerated().map { index, _ -> UInt8 in
            [0x6E, 0x80, 0xBE][safe: index] ?? 0xFF
        }
        XCTAssertThrowsError(try DDCPacket.decodeVCPReply(bytes, expecting: 0x10)) { error in
            guard case DDCError.nullMessage = error else {
                return XCTFail("expected nullMessage, got \(error)")
            }
        }
    }

    // MARK: Capability replies

    func testDecodesACapabilitiesChunk() throws {
        let payload: [UInt8] = Array("(prot(monitor)".utf8)
        var bytes: [UInt8] = [0x6E, 0x80 | UInt8(payload.count + 3), 0xE3, 0x00, 0x00]
        bytes.append(contentsOf: payload)
        bytes.append(DDCPacket.checksum(of: bytes, seed: DDCPacket.hostAddress))

        let chunk = try DDCPacket.decodeCapabilitiesReply(bytes)
        XCTAssertEqual(chunk.offset, 0)
        XCTAssertEqual(String(decoding: chunk.bytes, as: UTF8.self), "(prot(monitor)")
    }

    func testAnEmptyCapabilitiesChunkEndsTheString() throws {
        var bytes: [UInt8] = [0x6E, 0x83, 0xE3, 0x00, 0x40]
        bytes.append(DDCPacket.checksum(of: bytes, seed: DDCPacket.hostAddress))

        let chunk = try DDCPacket.decodeCapabilitiesReply(bytes)
        XCTAssertTrue(chunk.isEmpty)
        XCTAssertEqual(chunk.offset, 0x40)
    }

    // MARK: Checksums

    func testChecksumIsOrderIndependentAndSelfInverting() {
        let bytes: [UInt8] = [0x82, 0x01, 0x10, 0x44]
        XCTAssertEqual(
            DDCPacket.checksum(of: bytes, seed: 0),
            DDCPacket.checksum(of: bytes.reversed(), seed: 0))
        XCTAssertEqual(
            DDCPacket.checksum(of: bytes + [DDCPacket.checksum(of: bytes, seed: 0)], seed: 0), 0)
    }
}

extension Array {
    /// Bounds-checked subscript, so a test can build short fixtures without
    /// hand-padding them.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
