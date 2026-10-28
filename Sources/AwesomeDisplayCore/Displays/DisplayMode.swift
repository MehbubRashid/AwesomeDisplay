import CAwesomeDisplay
import CoreGraphics
import Foundation
import IOKit

/// One display mode as the window server sees it.
///
/// The window server's list is a superset of `CGDisplayCopyAllDisplayModes`.
/// On a typical third-party monitor the difference is the whole set of HiDPI
/// scaled modes: the panel can drive them, the window server has them, and the
/// public API simply never hands them out. Those are the "hidden resolutions".
public struct DisplayMode: Sendable, Identifiable, Equatable {
    /// Index into the window server's mode list for this display. Only
    /// meaningful for the display it came from.
    public let id: Int

    /// `IODisplayModeID`. This is what `CGSConfigureDisplayMode` takes and what
    /// `CGDisplayModeGetIODisplayModeID` returns, so it is the stable way to
    /// line a mode up against the public API.
    public let modeNumber: UInt32

    /// Logical size in points: what the desktop measures.
    public let width: Int
    public let height: Int

    /// Backing store size in pixels. Twice the logical size on a HiDPI mode.
    public let pixelWidth: Int
    public let pixelHeight: Int

    /// Backing scale factor. 2.0 is HiDPI.
    public let scale: Double

    public let refreshRate: Int
    public let bitsPerPixel: Int
    /// Effective pixel density at this mode, horizontal and vertical.
    public let dpi: (horizontal: Int, vertical: Int)

    /// `kDisplayMode*Flag` bits from IOGraphicsTypes.
    public let flags: UInt32

    public let isCurrent: Bool
    /// Whether the public `CGDisplayCopyAllDisplayModes` also lists this mode.
    /// `false` means only a tool like this can reach it.
    public let isPublic: Bool

    public let isProMotion: Bool
    public let isVariableRefreshRate: Bool
    /// Bottom of the refresh range on a ProMotion or VRR mode.
    public let minimumRefreshRate: Double?

    public var isHiDPI: Bool { scale > 1.5 }

    public var isValid: Bool { flags & UInt32(kDisplayModeValidFlag) != 0 }
    public var isSafe: Bool { flags & UInt32(kDisplayModeSafeFlag) != 0 }
    public var isDefault: Bool { flags & UInt32(kDisplayModeDefaultFlag) != 0 }
    public var isNative: Bool { flags & UInt32(kDisplayModeNativeFlag) != 0 }
    public var isStretched: Bool { flags & UInt32(kDisplayModeStretchedFlag) != 0 }
    public var isNeverShow: Bool { flags & UInt32(kDisplayModeNeverShowFlag) != 0 }
    /// Offered for mirroring only, not as a desktop resolution. This is the
    /// bucket most of a monitor's hidden HiDPI modes fall into.
    public var isMirrorOnly: Bool {
        flags & UInt32(kDisplayModeValidForMirroringFlag) != 0 && !isDefault && !isNative
    }

    /// Why the public API does not offer this mode.
    public var hiddenReasons: [String] {
        guard !isPublic else { return [] }
        var reasons: [String] = []
        if !isValid { reasons.append("not valid") }
        if isNeverShow { reasons.append("marked never-show") }
        if isStretched { reasons.append("stretched aspect") }
        if isMirrorOnly { reasons.append("mirroring only") }
        if flags & UInt32(kDisplayModeNotGraphicsQualityFlag) != 0 {
            reasons.append("below graphics quality")
        }
        if reasons.isEmpty { reasons.append("filtered by macOS") }
        return reasons
    }

    /// `3440x1440` or `1720x720 @2x`.
    public var resolutionText: String {
        isHiDPI ? "\(width)x\(height) @2x" : "\(width)x\(height)"
    }

    public var refreshRateText: String {
        guard refreshRate > 0 else { return "—" }
        if let minimum = minimumRefreshRate, minimum < Double(refreshRate) - 0.5 {
            return String(format: "%.0f-%d Hz", minimum, refreshRate)
        }
        return "\(refreshRate) Hz"
    }

    public static func == (lhs: DisplayMode, rhs: DisplayMode) -> Bool {
        lhs.id == rhs.id && lhs.modeNumber == rhs.modeNumber
    }
}

/// Enumerates and applies display modes.
public enum DisplayModes {
    /// Mode numbers the public API is willing to return for `display`.
    ///
    /// Asking for duplicate low-resolution modes keeps the comparison fair:
    /// without it, modes that merely share a size with another get filtered and
    /// would be misreported as hidden.
    private static func publicModeNumbers(for display: CGDirectDisplayID) -> Set<UInt32> {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] else {
            return []
        }
        return Set(modes.map { UInt32(bitPattern: $0.ioDisplayModeID) })
    }

    /// Every mode the window server knows for `display`, hidden ones included.
    public static func all(for display: CGDirectDisplayID) throws -> [DisplayMode] {
        let count = try SkyLight.numberOfDisplayModes(for: display)
        let current = try? SkyLight.currentDisplayModeIndex(for: display)
        let publicModes = publicModeNumbers(for: display)

        var modes: [DisplayMode] = []
        modes.reserveCapacity(count)

        for index in 0..<count {
            // A single unreadable entry should not lose the whole list: the
            // window server returns an error for stale indices while a display
            // is being reconfigured.
            guard var raw = try? SkyLight.displayModeDescription(for: display, at: index),
                ADDisplayModeDescriptionIsSane(&raw)
            else { continue }

            let scale = raw.density > 0 ? Double(raw.density) : 1
            modes.append(
                DisplayMode(
                    id: index,
                    modeNumber: raw.modeNumber,
                    width: Int(raw.width),
                    height: Int(raw.height),
                    pixelWidth: Int(raw.pixelWidth),
                    pixelHeight: Int(raw.pixelHeight),
                    scale: scale,
                    refreshRate: Int(raw.refreshRate),
                    bitsPerPixel: Int(raw.bitsPerPixel),
                    dpi: (Int(raw.dpiHorizontal), Int(raw.dpiVertical)),
                    flags: raw.flags,
                    isCurrent: index == current,
                    isPublic: publicModes.contains(raw.modeNumber),
                    isProMotion: SkyLight.isProMotion(display: display, modeIndex: index),
                    isVariableRefreshRate: SkyLight.isVariableRefreshRate(
                        display: display, modeIndex: index),
                    minimumRefreshRate: SkyLight.minimumRefreshRate(
                        display: display, modeIndex: index)))
        }
        return modes
    }

    public static func current(for display: CGDirectDisplayID) throws -> DisplayMode? {
        try all(for: display).first(where: \.isCurrent)
    }

    /// Modes the public API will not hand out.
    public static func hidden(for display: CGDirectDisplayID) throws -> [DisplayMode] {
        try all(for: display).filter { !$0.isPublic }
    }

    /// Switch `display` to a mode by its index in `all(for:)`.
    ///
    /// Wrapped in a display configuration transaction so the change is atomic.
    /// With `permanently: false` macOS reverts it when the session ends, which
    /// is the safer default for a mode that might not display.
    public static func apply(
        modeIndex: Int, to display: CGDirectDisplayID, permanently: Bool = false
    ) throws {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            throw DisplayError.apiFailure(
                call: "CGBeginDisplayConfiguration", status: begin.rawValue)
        }

        do {
            try SkyLight.configure(configuration, display: display, modeIndex: modeIndex)
        } catch {
            CGCancelDisplayConfiguration(configuration)
            throw error
        }

        let option: CGConfigureOption = permanently ? .permanently : .forSession
        let complete = CGCompleteDisplayConfiguration(configuration, option)
        guard complete == .success else {
            throw DisplayError.apiFailure(
                call: "CGCompleteDisplayConfiguration", status: complete.rawValue)
        }
    }

    /// Find a mode by what a person would type: logical size, and optionally a
    /// refresh rate and HiDPI preference.
    public static func match(
        in modes: [DisplayMode], width: Int, height: Int, refreshRate: Int? = nil,
        hiDPI: Bool? = nil
    ) -> DisplayMode? {
        let candidates = modes.filter { mode in
            guard mode.isValid, mode.width == width, mode.height == height else { return false }
            if let refreshRate, mode.refreshRate != refreshRate { return false }
            if let hiDPI, mode.isHiDPI != hiDPI { return false }
            return true
        }
        // Prefer what macOS itself would pick: a mode the public API offers,
        // then a safe one, then the highest refresh rate, then HiDPI over
        // native, then the deepest pixel format.
        return candidates.max { lhs, rhs in
            let left = (
                lhs.isPublic ? 1 : 0, lhs.isSafe ? 1 : 0, lhs.refreshRate, lhs.isHiDPI ? 1 : 0,
                lhs.bitsPerPixel
            )
            let right = (
                rhs.isPublic ? 1 : 0, rhs.isSafe ? 1 : 0, rhs.refreshRate, rhs.isHiDPI ? 1 : 0,
                rhs.bitsPerPixel
            )
            return left < right
        }
    }
}
