import CoreGraphics
import Foundation

/// Gives HiDPI to a display macOS will not offer it for.
///
/// Plenty of monitors are physically capable of a 2x desktop -- a 3440x1440
/// ultrawide can render a 1720x720 desktop at double density perfectly well --
/// but macOS only offers scaled modes to displays it considers dense enough,
/// and its own `scale-resolutions` list is the gate.
///
/// The trick is to stop asking. A virtual display *is* dense enough, because
/// we choose its physical size. Render the desktop there at 2x, then mirror
/// the real panel onto it: the real panel scans out a framebuffer that was
/// rendered at double density, pixel for pixel.
///
/// The mirror lives only as long as this object. Releasing it drops the
/// virtual display and macOS puts the real one back on its own.
public final class HiDPIEnabler {
    public let target: DisplayInfo
    public let virtualDisplay: VirtualDisplay
    /// Logical desktop size the display now presents.
    public let logicalSize: CGSize
    /// Pixels actually driven.
    public let pixelSize: CGSize

    private var mirrorActive = false

    /// Turn a native pixel size into the HiDPI pair that fits it.
    ///
    /// A 2x desktop needs exactly half the pixels per side. Odd dimensions
    /// round down, which loses a row or column rather than overshooting the
    /// panel.
    public static func hiDPIResolution(forPixelWidth width: Int, pixelHeight height: Int)
        -> VirtualDisplay.Specification.Resolution
    {
        VirtualDisplay.Specification.Resolution(width: width / 2, height: height / 2)
    }

    /// Whether this display is a candidate.
    ///
    /// A display that already has scaled modes does not need the trick, and a
    /// virtual one cannot be mirrored onto usefully.
    public static func isCandidate(_ display: DisplayInfo) -> Bool {
        !display.isVirtual && !display.hasScaledResolutions
    }

    /// Set up a HiDPI mirror for `target`.
    ///
    /// - Parameter logicalSize: the desktop size to render, in points. Defaults
    ///   to half the display's native pixel size, which is the lossless 2x
    ///   case.
    public init(
        target: DisplayInfo,
        logicalSize requested: VirtualDisplay.Specification.Resolution? = nil,
        refreshRate: Int? = nil
    ) throws {
        guard !target.isVirtual else {
            throw DisplayError.unsupported("cannot mirror a virtual display onto itself")
        }
        guard VirtualDisplay.isSupported else { throw DisplayError.virtualDisplayUnavailable }

        let native = target.pixelSize
        guard native.width > 0, native.height > 0 else {
            throw DisplayError.unsupported("\(target.name) did not report a pixel size")
        }

        let logical =
            requested
            ?? Self.hiDPIResolution(
                forPixelWidth: Int(native.width), pixelHeight: Int(native.height))
        guard logical.width > 0, logical.height > 0 else {
            throw DisplayError.invalidArgument("logical size must be positive")
        }

        let rate =
            refreshRate
            ?? (try? DisplayModes.current(for: target.id))?.refreshRate.nonZero
            ?? 60

        // Match the real panel's physical size so the virtual display reports
        // the same DPI the user is actually looking at. The backing store is
        // double the logical size, so this comes out at the real display's
        // density -- which is the point: the desktop should feel the same
        // size, just sharper.
        let diagonal = target.diagonalInches ?? 27

        let specification = VirtualDisplay.Specification(
            name: "\(target.name) HiDPI",
            resolutions: [logical],
            refreshRates: [rate],
            hiDPI: true,
            diagonalInches: diagonal,
            vendorID: 0xAD00,
            productID: 0x4849,  // "HI"
            serialNumber: target.serialNumber == 0 ? 1 : target.serialNumber,
            allow16K: logical.width * 2 > VirtualDisplay.maximumBackingSize
                || logical.height * 2 > VirtualDisplay.maximumBackingSize)

        self.target = target
        self.virtualDisplay = try VirtualDisplay(specification)
        self.logicalSize = CGSize(width: Double(logical.width), height: Double(logical.height))
        self.pixelSize = CGSize(
            width: Double(logical.width * 2), height: Double(logical.height * 2))

        try startMirroring()
    }

    /// Point the real display at the virtual display's framebuffer.
    private func startMirroring() throws {
        // Give the window server a moment to finish bringing the virtual
        // display up; mirroring a display that has no mode yet fails.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, virtualDisplay.info.pixelSize.width == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }

        try configure { configuration in
            let status = CGConfigureDisplayMirrorOfDisplay(
                configuration, target.id, virtualDisplay.displayID)
            guard status == .success else {
                throw DisplayError.apiFailure(
                    call: "CGConfigureDisplayMirrorOfDisplay", status: status.rawValue)
            }
        }
        mirrorActive = true

        try selectHiDPIMode()
    }

    /// Put the virtual display into its 2x mode.
    ///
    /// Setting up the mirror is not enough on its own. macOS matches the
    /// mirrored pair by pixel count, and the virtual display offers a 1x mode
    /// at exactly the panel's native size, so that is the one it picks -- same
    /// pixels, no HiDPI, no benefit. The 2x mode has the same pixel count and
    /// half the points, so it has to be asked for by name.
    private func selectHiDPIMode() throws {
        let modes = try DisplayModes.all(for: virtualDisplay.displayID)
        let wanted = modes.first { mode in
            mode.isHiDPI
                && mode.width == Int(logicalSize.width)
                && mode.height == Int(logicalSize.height)
        }
        guard let wanted else {
            throw DisplayError.unsupported(
                "the virtual display has no "
                    + "\(Int(logicalSize.width))x\(Int(logicalSize.height)) HiDPI mode")
        }
        guard !wanted.isCurrent else { return }
        try DisplayModes.apply(modeIndex: wanted.id, to: virtualDisplay.displayID)
    }

    /// Stop mirroring and put the real display back on its own.
    public func stop() {
        guard mirrorActive else { return }
        mirrorActive = false
        try? configure { configuration in
            _ = CGConfigureDisplayMirrorOfDisplay(
                configuration, target.id, kCGNullDirectDisplay)
        }
    }

    deinit {
        stop()
    }

    /// Run a display configuration transaction, cancelling it on any throw so
    /// a half-applied arrangement is never committed.
    private func configure(_ body: (CGDisplayConfigRef) throws -> Void) throws {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            throw DisplayError.apiFailure(
                call: "CGBeginDisplayConfiguration", status: begin.rawValue)
        }
        do {
            try body(configuration)
        } catch {
            CGCancelDisplayConfiguration(configuration)
            throw error
        }
        let complete = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard complete == .success else {
            throw DisplayError.apiFailure(
                call: "CGCompleteDisplayConfiguration", status: complete.rawValue)
        }
    }
}

extension Int {
    /// `nil` when zero, so a missing refresh rate falls through to a default
    /// rather than asking for a 0 Hz mode.
    var nonZero: Int? { self == 0 ? nil : self }
}
