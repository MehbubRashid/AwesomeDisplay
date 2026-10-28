import CAwesomeDisplay
import Foundation

/// Checks which private APIs this macOS build still exports.
///
/// Every feature in this project rests on undocumented symbols, and Apple is
/// free to move them in any release. Rather than discover that through a crash,
/// `Doctor` probes everything up front and names the feature each missing
/// symbol takes with it.
public enum Doctor {
    public struct Group: Sendable {
        public let name: String
        public let probes: [SymbolProbe]

        public var available: Int { probes.filter(\.isAvailable).count }
        public var isComplete: Bool { available == probes.count }
    }

    public struct Report: Sendable {
        public let osVersion: String
        public let architecture: String
        public let groups: [Group]
        /// The CGVirtualDisplay class family, which is checked through the
        /// Objective-C runtime rather than dlsym.
        public let virtualDisplayClassesAvailable: Bool

        public var totalProbes: Int { groups.reduce(0) { $0 + $1.probes.count } }
        public var availableProbes: Int { groups.reduce(0) { $0 + $1.available } }
        public var missing: [SymbolProbe] { groups.flatMap(\.probes).filter { !$0.isAvailable } }
        public var isHealthy: Bool { missing.isEmpty && virtualDisplayClassesAvailable }
    }

    public static func run() -> Report {
        Report(
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: currentArchitecture(),
            groups: [
                Group(name: "SkyLight (window server)", probes: SkyLight.probes),
                Group(name: "IOAVService (DDC/CI over I2C)", probes: IOAVService.probes),
                Group(name: "DisplayServices (Apple panels)", probes: DisplayServices.probes),
                Group(name: "CoreDisplay (identity)", probes: CoreDisplayInfo.probes),
                Group(name: "CoreBrightness (Night Shift, True Tone)", probes: ColorModes.probes),
                Group(name: "IOMobileFramebuffer (colour remap)", probes: Framebuffer.probes),
                Group(name: "OSD (native HUD)", probes: NativeOSD.probes),
            ],
            virtualDisplayClassesAvailable: ADPrivateClassesAvailable())
    }

    private static func currentArchitecture() -> String {
        #if arch(arm64)
            return "arm64"
        #elseif arch(x86_64)
            return "x86_64"
        #else
            return "unknown"
        #endif
    }
}
