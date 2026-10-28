import CoreGraphics
import Foundation
import IOKit

/// Framebuffer-level colour remapping, through IOMobileFramebuffer.
///
/// This is the inversion/greyscale path that works below the window server, so
/// it covers screen captures and hardware overlays that a gamma table or a
/// tinted window would miss.
public enum Framebuffer: SymbolProbing {
    /// Remap modes accepted by `IOMobileFramebufferSetColorRemapMode`.
    public enum RemapMode: UInt32, CaseIterable, Sendable {
        case normal = 0
        case inverted = 1
        case greyscale = 2
        case invertedGreyscale = 3

        public var name: String {
            switch self {
            case .normal: return "normal"
            case .inverted: return "inverted"
            case .greyscale: return "greyscale"
            case .invertedGreyscale: return "inverted-greyscale"
            }
        }
    }

    private static let open = PrivateSymbol<
        @convention(c) (
            io_service_t, task_port_t, UInt32, UnsafeMutablePointer<UnsafeMutableRawPointer?>
        ) -> IOReturn
    >("IOMobileFramebufferOpen", in: .ioMobileFramebuffer)

    private static let setColorRemapMode = PrivateSymbol<
        @convention(c) (UnsafeMutableRawPointer, UInt32) -> IOReturn
    >("IOMobileFramebufferSetColorRemapMode", in: .ioMobileFramebuffer)

    public static var isAvailable: Bool { open.isAvailable && setColorRemapMode.isAvailable }

    /// Class names that provide a framebuffer, newest first.
    private static let serviceClasses = ["AppleCLCD2", "AppleCLCD", "IOMobileFramebuffer"]

    /// Apply a remap mode to every framebuffer this Mac has.
    ///
    /// The call is per-framebuffer rather than per-display, and a framebuffer
    /// can back more than one display, so this is intentionally all-or-nothing
    /// rather than taking a display ID.
    public static func setRemapMode(_ mode: RemapMode) throws {
        let openFunction = try open.require()
        let setFunction = try setColorRemapMode.require()

        var applied = 0
        for className in serviceClasses {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
                == kIOReturnSuccess
            else { continue }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                var connection: UnsafeMutableRawPointer?
                guard openFunction(service, mach_task_self_, 0, &connection) == kIOReturnSuccess,
                    let connection
                else { continue }
                if setFunction(connection, mode.rawValue) == kIOReturnSuccess {
                    applied += 1
                }
            }
            if applied > 0 { break }
        }

        guard applied > 0 else {
            throw DisplayError.unsupported(
                "no framebuffer accepted a colour remap (tried \(serviceClasses.joined(separator: ", ")))"
            )
        }
    }

    public static var probes: [SymbolProbe] {
        [
            SymbolProbe(
                name: open.name, framework: "IOMobileFramebuffer", isAvailable: open.isAvailable,
                usedFor: "opening a framebuffer for colour remapping"),
            SymbolProbe(
                name: setColorRemapMode.name, framework: "IOMobileFramebuffer",
                isAvailable: setColorRemapMode.isAvailable,
                usedFor: "inverted and greyscale colour modes"),
        ]
    }
}
