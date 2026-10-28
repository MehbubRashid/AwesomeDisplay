import Foundation

/// DDC/CI wire format.
///
/// Everything here is a pure function over bytes: no I/O, no state, no system
/// calls. That is deliberate -- the framing rules are the part most likely to
/// be wrong and the part hardest to debug against real hardware, so they are
/// kept where a unit test can cover every branch.
///
/// The protocol is MCCS (VESA Monitor Control Command Set) carried over I²C.
/// A host writes to chip address 0x37; the monitor answers from the same
/// address. Both directions are checksummed with a plain XOR, seeded with the
/// addresses that never appear on the wire.
public enum DDCPacket {
    /// Destination address used in the checksum seed. The monitor's 7-bit
    /// address 0x37 shifted left into its 8-bit write form.
    public static let destinationAddress: UInt8 = 0x6E

    /// The host's address, which the monitor uses to seed reply checksums.
    public static let hostAddress: UInt8 = 0x50

    /// Standard sub-address (the I²C register offset DDC/CI writes land on).
    public static let sourceAddress: UInt8 = 0x51

    /// Sub-address used by displays that answer on the alternate channel.
    public static let alternateSourceAddress: UInt8 = 0x50

    // MARK: Opcodes

    public enum Opcode: UInt8 {
        case getVCPFeature = 0x01
        case getVCPFeatureReply = 0x02
        case setVCPFeature = 0x03
        case saveCurrentSettings = 0x0C
        case capabilitiesRequest = 0xF3
        case capabilitiesReply = 0xE3
    }

    /// Build the bytes to hand `IOAVServiceWriteI2C`.
    ///
    /// The frame is `[0x80 | length, payload..., checksum]`, where the checksum
    /// XORs the destination and source addresses in even though neither is
    /// transmitted -- the I²C layer supplies them, but both ends still fold
    /// them into the sum.
    public static func encode(payload: [UInt8], sourceAddress: UInt8 = sourceAddress) -> [UInt8] {
        precondition(payload.count <= 0x7F, "DDC payload cannot exceed 127 bytes")
        var frame: [UInt8] = [0x80 | UInt8(payload.count)]
        frame.append(contentsOf: payload)
        frame.append(checksum(of: frame, seed: destinationAddress ^ sourceAddress))
        return frame
    }

    /// `Set VCP Feature`: write a 16-bit value to one control.
    public static func setVCP(code: UInt8, value: UInt16) -> [UInt8] {
        encode(payload: [
            Opcode.setVCPFeature.rawValue, code, UInt8(value >> 8), UInt8(value & 0xFF),
        ])
    }

    /// `Get VCP Feature`: ask for one control's current and maximum value.
    public static func getVCP(code: UInt8) -> [UInt8] {
        encode(payload: [Opcode.getVCPFeature.rawValue, code])
    }

    /// `Capabilities Request`: fetch the capability string 32 bytes at a time.
    public static func capabilitiesRequest(offset: UInt16) -> [UInt8] {
        encode(payload: [
            Opcode.capabilitiesRequest.rawValue, UInt8(offset >> 8), UInt8(offset & 0xFF),
        ])
    }

    /// `Save Current Settings`: commit volatile changes to the monitor's
    /// non-volatile memory. Some panels need this, most do it themselves, and
    /// a few wear out their EEPROM if you send it on every change.
    public static func saveCurrentSettings() -> [UInt8] {
        encode(payload: [Opcode.saveCurrentSettings.rawValue])
    }

    /// XOR every byte together, starting from `seed`.
    public static func checksum(of bytes: [UInt8], seed: UInt8) -> UInt8 {
        bytes.reduce(seed, ^)
    }

    // MARK: Replies

    /// A decoded `Get VCP Feature` reply.
    public struct VCPReply: Equatable, Sendable {
        public let code: UInt8
        /// Current value.
        public let current: UInt16
        /// Highest value the monitor accepts for this control.
        public let maximum: UInt16
        /// `false` for continuous controls like brightness, `true` for
        /// enumerated ones like input source, where `maximum` is meaningless.
        public let isSetOfValues: Bool

        /// Current value as a fraction of the maximum.
        public var fraction: Double {
            maximum > 0 ? Double(current) / Double(maximum) : 0
        }
    }

    /// A DDC/CI null message: `6E 80 BE`.
    ///
    /// Source address, a length byte of zero, and the checksum that follows
    /// from them. A monitor sends this when it parsed a request and has
    /// nothing to say -- which is a different situation from a monitor that
    /// never drove the bus at all, and worth telling the two apart.
    public static func isNullMessage(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3 else { return false }
        guard bytes[0] == destinationAddress, bytes[1] & 0x7F == 0 else { return false }
        return bytes[2] == checksum(of: [bytes[0], bytes[1]], seed: hostAddress)
    }

    /// Decode a reply to `getVCP`.
    ///
    /// Layout after the two bytes the I²C layer strips:
    /// ```
    /// [0] 0x6E   source address echoed back
    /// [1] 0x88   0x80 | length (always 8 for this reply)
    /// [2] 0x02   Get VCP Feature Reply
    /// [3] result 0 = ok, 1 = unsupported VCP code
    /// [4] code   the VCP code being reported
    /// [5] type   0 = continuous, 1 = set of values
    /// [6] [7]    maximum, big-endian
    /// [8] [9]    current, big-endian
    /// [10]       checksum
    /// ```
    public static func decodeVCPReply(_ bytes: [UInt8], expecting code: UInt8? = nil) throws
        -> VCPReply
    {
        guard bytes.count >= 11 else { throw DDCError.readFailed }
        if isNullMessage(bytes) { throw DDCError.nullMessage }

        guard bytes[2] == Opcode.getVCPFeatureReply.rawValue else {
            throw DDCError.malformedReply(opcode: bytes[2])
        }
        guard bytes[3] == 0 else {
            // Result 1 is the monitor saying it does not implement the code.
            if bytes[3] == 1, let code { throw DDCError.unsupportedVCP(code) }
            throw DDCError.monitorReportedError(code: bytes[3])
        }
        if let code, bytes[4] != code {
            // The monitor answered about a different control, which means a
            // stale reply is still sitting in its buffer.
            throw DDCError.malformedReply(opcode: bytes[4])
        }

        try verifyReplyChecksum(bytes)

        return VCPReply(
            code: bytes[4],
            current: UInt16(bytes[8]) << 8 | UInt16(bytes[9]),
            maximum: UInt16(bytes[6]) << 8 | UInt16(bytes[7]),
            isSetOfValues: bytes[5] == 1)
    }

    /// One 32-byte slice of the capability string.
    public struct CapabilitiesChunk: Equatable, Sendable {
        public let offset: UInt16
        public let bytes: [UInt8]
        public var isEmpty: Bool { bytes.isEmpty }
    }

    /// Decode a reply to `capabilitiesRequest`.
    ///
    /// Layout: `[0x6E, 0x80|len, 0xE3, offsetHigh, offsetLow, data…, checksum]`.
    /// An empty data section means the string has ended.
    public static func decodeCapabilitiesReply(_ bytes: [UInt8]) throws -> CapabilitiesChunk {
        guard bytes.count >= 6 else { throw DDCError.readFailed }
        if isNullMessage(bytes) { throw DDCError.nullMessage }
        guard bytes[2] == Opcode.capabilitiesReply.rawValue else {
            throw DDCError.malformedReply(opcode: bytes[2])
        }

        let length = Int(bytes[1] & 0x7F)
        // length counts the opcode and two offset bytes as well as the data.
        guard length >= 3, bytes.count >= length + 3 else { throw DDCError.readFailed }

        try verifyReplyChecksum(Array(bytes.prefix(length + 3)))

        let offset = UInt16(bytes[3]) << 8 | UInt16(bytes[4])
        let data = Array(bytes[5..<(length + 2)])
        return CapabilitiesChunk(offset: offset, bytes: data)
    }

    /// Check the trailing XOR checksum of a reply.
    ///
    /// Replies seed from `hostAddress` rather than the destination address,
    /// because the monitor is computing it from its own point of view.
    public static func verifyReplyChecksum(_ bytes: [UInt8]) throws {
        guard let received = bytes.last, bytes.count >= 2 else { throw DDCError.readFailed }
        let computed = checksum(of: Array(bytes.dropLast()), seed: hostAddress)
        guard computed == received else {
            throw DDCError.checksumMismatch(expected: computed, received: received)
        }
    }
}
