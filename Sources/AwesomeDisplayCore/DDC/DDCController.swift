import CoreGraphics
import Foundation
import IOKit

/// Drives DDC/CI on one display.
///
/// Two things make DDC unreliable and both are handled here rather than by
/// callers:
///
/// * **Timing.** Monitors need a gap between the host writing and reading, and
///   a longer one after an error. The defaults below are conservative; panels
///   that cope with less can be sped up per display.
/// * **Overlap.** A second transaction started before the first finishes gets
///   the first one's reply. Every transaction in the process therefore runs on
///   one serial queue, including across displays -- the cost is latency on a
///   multi-monitor setup, and the alternative is replies landing on the wrong
///   display.
public final class DDCController {
    /// Timing and retry policy for one display.
    public struct Policy: Sendable {
        /// Pause before each write.
        public var writeDelay: TimeInterval
        /// Pause between a write and the matching read.
        public var readDelay: TimeInterval
        /// Pause after a failed attempt, before retrying.
        public var retryDelay: TimeInterval
        /// Attempts for a write with no reply expected.
        public var writeAttempts: Int
        /// Attempts for a full write-then-read transaction.
        public var readAttempts: Int

        public static let `default` = Policy(
            writeDelay: 0.010, readDelay: 0.040, retryDelay: 0.040,
            writeAttempts: 2, readAttempts: 4)

        /// For panels that need more room. Slower but more likely to answer.
        public static let patient = Policy(
            writeDelay: 0.030, readDelay: 0.090, retryDelay: 0.120,
            writeAttempts: 3, readAttempts: 6)

        public init(
            writeDelay: TimeInterval, readDelay: TimeInterval, retryDelay: TimeInterval,
            writeAttempts: Int, readAttempts: Int
        ) {
            self.writeDelay = writeDelay
            self.readDelay = readDelay
            self.retryDelay = retryDelay
            self.writeAttempts = max(1, writeAttempts)
            self.readAttempts = max(1, readAttempts)
        }
    }

    /// The one queue every DDC transaction in this process runs on.
    ///
    /// Named to match what the protocol needs rather than what it contains:
    /// serialisation here is about the I²C bus, not about our own state.
    private static let busQueue = DispatchQueue(
        label: "pro.awesomedisplay.ddc-bus", qos: .userInitiated)

    public let display: DisplayInfo
    public var policy: Policy

    private let handle: IOAVServiceHandle
    /// Which I²C address this display answers on. Resolved on first use.
    private var chip: IOAVServiceHandle.ChipAddress
    private var chipConfirmed: Bool

    public var chipAddress: UInt32 { chip.rawValue }
    public var isChipAddressConfirmed: Bool { chipConfirmed }

    public init(
        display: DisplayInfo, handle: IOAVServiceHandle, policy: Policy = .default,
        chip: IOAVServiceHandle.ChipAddress = .ddc
    ) {
        self.display = display
        self.handle = handle
        self.policy = policy
        self.chip = chip
        self.chipConfirmed = false
    }

    /// Open a controller for `display`, or throw if it has no AV service.
    public static func open(for display: DisplayInfo, policy: Policy = .default) throws
        -> DDCController
    {
        guard !display.isVirtual else {
            throw DisplayError.unsupported("virtual displays have no I2C bus")
        }
        let handle = try AVServiceLocator.openService(for: display)
        return DDCController(display: display, handle: handle, policy: policy)
    }

    // MARK: Transactions

    /// Send a frame and expect no answer.
    public func write(_ frame: [UInt8]) throws {
        try Self.busQueue.sync {
            try performWrite(frame, attempts: policy.writeAttempts)
        }
    }

    /// Send a frame, then read `replyLength` bytes back.
    ///
    /// The whole exchange is retried as a unit: a monitor that returns a
    /// malformed reply usually has a stale one buffered, and re-reading without
    /// re-asking just returns the same garbage.
    public func writeThenRead(_ frame: [UInt8], replyLength: Int) throws -> [UInt8] {
        try Self.busQueue.sync {
            var lastError: Error = DDCError.readFailed

            for attempt in 0..<policy.readAttempts {
                if attempt > 0 { Thread.sleep(forTimeInterval: policy.retryDelay) }
                do {
                    try performWrite(frame, attempts: 1)
                    Thread.sleep(forTimeInterval: policy.readDelay)

                    let (status, reply) = handle.read(
                        count: replyLength, from: chip, offset: UInt32(DDCPacket.sourceAddress))
                    guard status == kIOReturnSuccess else { throw DDCError.readFailed }
                    // An all-zero buffer means the monitor never drove the bus.
                    guard reply.contains(where: { $0 != 0 }) else { throw DDCError.readFailed }
                    // A null message is the monitor's final answer, not a
                    // transient fault: retrying only asks it to say no again.
                    if DDCPacket.isNullMessage(reply) { throw DDCError.nullMessage }
                    return reply
                } catch DDCError.nullMessage {
                    throw DisplayError.ddc(.nullMessage)
                } catch {
                    lastError = error
                }
            }
            throw DisplayError.ddc(lastError as? DDCError ?? .readFailed)
        }
    }

    /// Must be called on `busQueue`.
    private func performWrite(_ frame: [UInt8], attempts: Int) throws {
        for attempt in 0..<attempts {
            if attempt > 0 { Thread.sleep(forTimeInterval: policy.retryDelay) }
            Thread.sleep(forTimeInterval: policy.writeDelay)

            let status = handle.write(
                frame, to: chip, offset: UInt32(DDCPacket.sourceAddress))
            if status == kIOReturnSuccess { return }
        }
        throw DDCError.writeFailed
    }

    // MARK: VCP

    /// Read one VCP control.
    public func getVCP(_ code: UInt8) throws -> DDCPacket.VCPReply {
        let reply = try writeThenRead(DDCPacket.getVCP(code: code), replyLength: 11)
        return try DDCPacket.decodeVCPReply(reply, expecting: code)
    }

    /// Write one VCP control.
    ///
    /// DDC/CI gives no acknowledgement, so this returns as soon as the bytes
    /// are out. Use `getVCP` afterwards to confirm the monitor took it.
    public func setVCP(_ code: UInt8, value: UInt16) throws {
        try write(DDCPacket.setVCP(code: code, value: value))
    }

    /// Commit volatile settings to the monitor's non-volatile memory.
    ///
    /// Not called automatically: most panels persist on their own, and the ones
    /// that do not have a finite number of EEPROM writes.
    public func saveSettings() throws {
        try write(DDCPacket.saveCurrentSettings())
    }

    /// Fetch and parse the MCCS capability string.
    ///
    /// The string arrives 32 bytes at a time, each chunk tagged with its
    /// offset. A chunk with no data ends it.
    public func capabilities() throws -> MCCSCapabilities {
        var assembled: [UInt8] = []
        var offset: UInt16 = 0

        // A capability string longer than this is a monitor that is not
        // answering properly, not a monitor with a lot to say.
        let maximumLength = 4096

        while assembled.count < maximumLength {
            let reply = try writeThenRead(
                DDCPacket.capabilitiesRequest(offset: offset), replyLength: 64)
            let chunk = try DDCPacket.decodeCapabilitiesReply(reply)
            guard chunk.offset == offset else {
                throw DisplayError.ddc(.malformedReply(opcode: UInt8(chunk.offset & 0xFF)))
            }
            if chunk.isEmpty { break }
            assembled.append(contentsOf: chunk.bytes)
            offset += UInt16(chunk.bytes.count)
        }

        let text = String(decoding: assembled, as: UTF8.self)
        return MCCSCapabilities.parse(text)
    }

    // MARK: Probing

    /// How much of DDC/CI a display actually implements.
    ///
    /// Plenty of monitors accept commands and never answer questions. That is
    /// not a broken display and not a failure to detect one: brightness,
    /// contrast, input switching and volume all work on such a panel, as long
    /// as the host remembers the values itself rather than asking. Treating
    /// a silent monitor as having no DDC at all -- which this code used to do
    /// -- throws away a display's entire hardware control.
    public enum Capability: Equatable, Sendable {
        /// The monitor answers Get VCP. Everything works, values can be read
        /// back, and the capability string is available.
        case readWrite
        /// The monitor takes writes but never answers reads.
        case writeOnly(WriteOnlyEvidence)
        /// Nothing on this bus is listening.
        case unavailable

        /// Why we concluded a display is write-only. Worth keeping, because
        /// the two cases carry different confidence.
        public enum WriteOnlyEvidence: Equatable, Sendable {
            /// The monitor replied with a DDC/CI null message. Its command
            /// processor is demonstrably present at this address and simply
            /// does not implement reads. Strong evidence.
            case nullMessage
            /// Reads produce nothing, but the EDID EEPROM on the same bus
            /// answers, so the service, bus and addressing are all good.
            /// Weaker: the monitor might have no DDC at all.
            case busVerifiedButSilent
        }

        public var canRead: Bool { self == .readWrite }
        public var canWrite: Bool { self != .unavailable }

        public var summary: String {
            switch self {
            case .readWrite: return "reads and writes"
            case .writeOnly(.nullMessage):
                return "writes only (answers reads with a null message)"
            case .writeOnly(.busVerifiedButSilent):
                return "writes only (bus verified, no reply to reads)"
            case .unavailable: return "unavailable"
            }
        }
    }

    private var probedCapability: Capability?

    /// What this display supports, probed once and cached.
    ///
    /// The probe reads, because a reply is the only thing that proves both the
    /// address and full capability at once. When the read fails it does *not*
    /// give up: a null message pins the controller to that address, and a
    /// working EDID read proves the bus. Either way writing is still on the
    /// table.
    @discardableResult
    public func probeCapability() -> Capability {
        if let probedCapability { return probedCapability }

        var sawNullMessage = false

        // Probing is latency the user waits through, and a display that will
        // answer answers quickly. Retrying hard here only lengthens the gap
        // before the UI knows what it is dealing with.
        let fullPolicy = policy
        policy = Policy(
            writeDelay: policy.writeDelay, readDelay: policy.readDelay,
            retryDelay: policy.retryDelay, writeAttempts: 1, readAttempts: 2)
        defer { policy = fullPolicy }

        for candidate in [IOAVServiceHandle.ChipAddress.ddc, .ddcAlternate] {
            chip = candidate
            // Luminance is the one control essentially every DDC monitor has,
            // which makes it the cheapest probe.
            do {
                _ = try getVCP(VCP.luminance.code)
                // A reply is the only thing that proves an address. This is
                // the sole route to the alternate address for that reason.
                chipConfirmed = true
                lastProbeError = nil
                probedCapability = .readWrite
                return .readWrite
            } catch {
                lastProbeError = error
                if case DisplayError.ddc(.nullMessage) = error { sawNullMessage = true }
            }
        }

        // Nothing answered, so the address cannot be deduced from a reply.
        // Fall back to 0x37, which the standard specifies and which is what
        // the overwhelming majority of displays use. Deducing an address from
        // *which* address produced a null message does not work: this Mac's
        // display coprocessor returns the same buffered null message for both,
        // so the two are indistinguishable on a read.
        chip = .ddc

        let capability: Capability
        if sawNullMessage {
            // A null message is the monitor's command processor speaking. It
            // is present and parsing; it simply will not answer.
            chipConfirmed = true
            capability = .writeOnly(.nullMessage)
        } else if !display.isBuiltin, busResponds() {
            // Weaker: the EEPROM answering proves the bus and the service, but
            // says nothing about a command processor. Only worth assuming for
            // an external panel -- a built-in has an EDID EEPROM and no MCCS
            // controller at all, so the same evidence would be misleading.
            capability = .writeOnly(.busVerifiedButSilent)
        } else {
            capability = .unavailable
        }

        probedCapability = capability
        return capability
    }

    /// Force a specific I²C address.
    ///
    /// Only needed for a display that is both write-only and on the alternate
    /// address: with no reply there is no way to detect that combination, so
    /// it has to be asserted from outside.
    public func overrideChipAddress(_ address: IOAVServiceHandle.ChipAddress) {
        chip = address
        chipConfirmed = true
        if probedCapability == nil || probedCapability == .unavailable {
            probedCapability = .writeOnly(.busVerifiedButSilent)
        }
    }

    /// Why the last probe could not read. Kept for diagnostics.
    public private(set) var lastProbeError: Error?

    /// Whether this display can be controlled at all, by any means.
    public var isControllable: Bool { probeCapability().canWrite }

    /// Whether values can be read back from the monitor.
    public var canReadValues: Bool { probeCapability().canRead }

    /// Read the first bytes of the EDID straight off the EEPROM at chip 0x50.
    ///
    /// This is the control for every DDC failure: the EEPROM is a dumb device
    /// on the same bus that answers unconditionally. If this returns a valid
    /// EDID header while VCP requests do not answer, the bus, the service
    /// handle and the addressing are all fine and the monitor is the one
    /// declining -- which is a very different problem from talking to the
    /// wrong display.
    public func busResponds() -> Bool {
        Self.busQueue.sync {
            let (status, bytes) = handle.read(count: 8, from: .edid, offset: 0)
            guard status == kIOReturnSuccess else { return false }
            return Array(bytes.prefix(8)) == EDIDParser.header
        }
    }

}
