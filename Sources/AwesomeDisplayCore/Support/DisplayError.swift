import CoreGraphics
import Foundation

/// Everything the core can fail with.
public enum DisplayError: Error, CustomStringConvertible, Equatable {
    /// A private symbol this macOS build does not export.
    case symbolUnavailable(name: String, framework: String)
    /// The CGVirtualDisplay class family is gone.
    case virtualDisplayUnavailable
    case noSuchDisplay(CGDirectDisplayID)
    /// No `IOAVService` could be opened for the display, so DDC is impossible.
    /// Built-in panels and most display-over-USB-C hubs land here.
    case noAVService(CGDirectDisplayID)
    case ddc(DDCError)
    case edid(EDIDError)
    /// A CoreGraphics or SkyLight call returned a non-zero status.
    case apiFailure(call: String, status: Int32)
    /// The app does not own the console session, so changing gamma tables or
    /// the display configuration would affect somebody else's session.
    case notConsoleOwner(operation: String)
    case invalidArgument(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case let .symbolUnavailable(name, framework):
            return "\(framework) no longer exports \(name) on this macOS build"
        case .virtualDisplayUnavailable:
            return "the CGVirtualDisplay classes are not present on this macOS build"
        case let .noSuchDisplay(id):
            return "no display with ID \(id)"
        case let .noAVService(id):
            return
                "display \(id) has no IOAVService (built-in panels and some docks cannot do DDC)"
        case let .ddc(error):
            return "DDC: \(error)"
        case let .edid(error):
            return "EDID: \(error)"
        case let .apiFailure(call, status):
            return "\(call) failed with status \(status)"
        case let .notConsoleOwner(operation):
            return "cannot \(operation): this process does not own the console session"
        case let .invalidArgument(message):
            return "invalid argument: \(message)"
        case let .unsupported(message):
            return "unsupported: \(message)"
        }
    }
}

/// DDC/CI transaction outcomes.
///
/// The ordering mirrors how far a transaction got before it failed, which is
/// what the retry logic keys off: a write that never left the host is worth
/// retrying, a monitor that answered with an error code is not.
public enum DDCError: Error, CustomStringConvertible, Equatable {
    /// The service handle went away mid-transaction (display unplugged).
    case serviceLost
    /// `IOAVServiceWriteI2C` returned non-zero for every attempt.
    case writeFailed
    /// `IOAVServiceReadI2C` returned non-zero for every attempt.
    case readFailed
    /// The reply was not a VCP feature reply (byte 2 was not 0x02).
    case malformedReply(opcode: UInt8)
    /// The monitor sent a well-formed DDC/CI null message: it parsed the
    /// request and declined to answer. Distinct from silence, and the usual
    /// sign that DDC/CI is switched off in the monitor's own menu, that the
    /// panel does not implement it, or that another process drained the reply.
    case nullMessage
    /// The monitor reported an error in the reply's result byte.
    case monitorReportedError(code: UInt8)
    /// The reply's trailing XOR checksum did not match.
    case checksumMismatch(expected: UInt8, received: UInt8)
    /// The monitor does not advertise this VCP code in its capability string.
    case unsupportedVCP(UInt8)

    public var description: String {
        switch self {
        case .serviceLost: return "display service disappeared"
        case .writeFailed: return "I2C write failed"
        case .readFailed: return "I2C read failed"
        case let .malformedReply(opcode):
            return String(format: "malformed reply (opcode 0x%02X, expected 0x02)", opcode)
        case .nullMessage:
            return
                "monitor answered with a DDC/CI null message -- it understood the request "
                + "but has no reply. Check that DDC/CI is enabled in the monitor's own menu, "
                + "and that no other display utility is polling it"
        case let .monitorReportedError(code):
            return String(format: "monitor reported error code 0x%02X", code)
        case let .checksumMismatch(expected, received):
            return String(
                format: "checksum mismatch (computed 0x%02X, monitor sent 0x%02X)", expected,
                received)
        case let .unsupportedVCP(code):
            return String(format: "monitor does not support VCP 0x%02X", code)
        }
    }
}

public enum EDIDError: Error, CustomStringConvertible, Equatable {
    case tooShort(bytes: Int)
    case badHeader
    case badChecksum(block: Int, computed: UInt8, stored: UInt8)
    /// A panel write was asked for in a chunk larger than the EEPROM accepts.
    case chunkTooLarge(Int)

    public var description: String {
        switch self {
        case let .tooShort(bytes): return "need at least 128 bytes, got \(bytes)"
        case .badHeader: return "missing the 00 FF FF FF FF FF FF 00 header"
        case let .badChecksum(block, computed, stored):
            return String(
                format: "block %d checksum is 0x%02X but should be 0x%02X", block, stored, computed)
        case let .chunkTooLarge(size): return "chunk of \(size) bytes exceeds 256"
        }
    }
}
