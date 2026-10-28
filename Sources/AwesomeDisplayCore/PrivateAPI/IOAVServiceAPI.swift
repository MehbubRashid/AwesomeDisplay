import CoreGraphics
import Foundation
import IOKit

/// `IOAVService` is the Apple Silicon path to a monitor's I²C bus. On Intel
/// Macs the same job was done by `IOI2CInterface`; on Apple Silicon that is
/// gone and this is the only way to speak DDC/CI.
///
/// A service handle is a `CFTypeRef` with no public type, so it is wrapped by
/// `IOAVServiceHandle` below to get deterministic lifetime.
public enum IOAVService: SymbolProbing {
    fileprivate static let createWithService = PrivateSymbol<
        @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    >("IOAVServiceCreateWithService", in: .global)

    fileprivate static let readI2C = PrivateSymbol<
        @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    >("IOAVServiceReadI2C", in: .global)

    fileprivate static let writeI2C = PrivateSymbol<
        @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
    >("IOAVServiceWriteI2C", in: .global)

    fileprivate static let copyEDID = PrivateSymbol<
        @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    >("IOAVServiceCopyEDID", in: .global)

    fileprivate static let setVirtualEDIDMode = PrivateSymbol<
        @convention(c) (CFTypeRef, UnsafeMutablePointer<UInt32>, CFData?) -> IOReturn
    >("IOAVServiceSetVirtualEDIDMode", in: .global)

    public static var isAvailable: Bool {
        createWithService.isAvailable && readI2C.isAvailable && writeI2C.isAvailable
    }

    /// Open a service handle for an IORegistry entry.
    ///
    /// The caller owns the returned handle; releasing it closes the connection.
    public static func open(service: io_service_t) throws -> IOAVServiceHandle {
        let function = try createWithService.require()
        guard let unmanaged = function(kCFAllocatorDefault, service) else {
            throw DisplayError.apiFailure(call: "IOAVServiceCreateWithService", status: -1)
        }
        return IOAVServiceHandle(unmanaged.takeRetainedValue())
    }

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: createWithService.name, framework: "IOKit",
                isAvailable: createWithService.isAvailable, usedFor: "opening a monitor's I2C bus"),
            SymbolProbe(
                name: readI2C.name, framework: "IOKit", isAvailable: readI2C.isAvailable,
                usedFor: "reading DDC/CI replies"),
            SymbolProbe(
                name: writeI2C.name, framework: "IOKit", isAvailable: writeI2C.isAvailable,
                usedFor: "sending DDC/CI commands"),
            SymbolProbe(
                name: copyEDID.name, framework: "IOKit", isAvailable: copyEDID.isAvailable,
                usedFor: "reading EDID over I2C"),
            SymbolProbe(
                name: setVirtualEDIDMode.name, framework: "IOKit",
                isAvailable: setVirtualEDIDMode.isAvailable,
                usedFor: "applying a custom EDID without writing to the monitor"),
        ]
    }
}

/// An open connection to one display's AV service.
///
/// Thread safety is the caller's job. `DDCController` is the only thing that
/// should drive a handle, and it serialises every transaction.
public final class IOAVServiceHandle {
    private let service: CFTypeRef

    init(_ service: CFTypeRef) {
        self.service = service
    }

    /// Standard I²C addresses on a display's bus.
    public enum ChipAddress: UInt32, Sendable {
        /// DDC/CI command channel. The usual one.
        case ddc = 0x37
        /// Alternate DDC/CI channel. Some displays behind a DisplayPort MST hub
        /// or a Thunderbolt dock answer here instead; which one applies is
        /// decided by how the IORegistry search found the display.
        case ddcAlternate = 0xB7
        /// EDID EEPROM.
        case edid = 0x50
    }

    public func write(_ bytes: [UInt8], to chip: ChipAddress, offset: UInt32) -> IOReturn {
        guard let function = IOAVService.writeI2C.function else { return kIOReturnUnsupported }
        return bytes.withUnsafeBytes { buffer in
            function(service, chip.rawValue, offset, buffer.baseAddress!, UInt32(bytes.count))
        }
    }

    public func read(count: Int, from chip: ChipAddress, offset: UInt32) -> (IOReturn, [UInt8]) {
        guard let function = IOAVService.readI2C.function else {
            return (kIOReturnUnsupported, [])
        }
        var buffer = [UInt8](repeating: 0, count: count)
        let status = buffer.withUnsafeMutableBytes { raw in
            function(service, chip.rawValue, offset, raw.baseAddress!, UInt32(count))
        }
        return (status, buffer)
    }

    /// The display's EDID as the AV service reports it. This is the parsed-out
    /// copy macOS keeps, not a fresh EEPROM read.
    public func copyEDID() throws -> Data {
        let function = try IOAVService.copyEDID.require()
        var out: Unmanaged<CFData>?
        let status = function(service, &out)
        guard status == kIOReturnSuccess, let data = out?.takeRetainedValue() else {
            throw DisplayError.apiFailure(call: "IOAVServiceCopyEDID", status: status)
        }
        return data as Data
    }

    /// Override the EDID macOS sees for this display, without touching the
    /// monitor's EEPROM.
    ///
    /// This is the safe half of the custom-EDID feature: nothing is written to
    /// the panel, and unplugging the display undoes it. Pass `nil` to go back
    /// to the real EDID.
    public func setVirtualEDID(_ edid: Data?) throws {
        let function = try IOAVService.setVirtualEDIDMode.require()
        var mode: UInt32 = edid == nil ? 0 : 1
        let status = function(service, &mode, edid as CFData?)
        guard status == kIOReturnSuccess else {
            throw DisplayError.apiFailure(call: "IOAVServiceSetVirtualEDIDMode", status: status)
        }
    }
}
