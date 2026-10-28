import CAwesomeDisplay
import CoreGraphics
import Foundation

/// A virtual display: a screen macOS treats as real, backed by nothing.
///
/// Useful for three things: a headless Mac that needs a desktop to render
/// into, a resolution the attached panel cannot do, and HiDPI on a display
/// that macOS will not offer it for (see `HiDPIEnabler`).
///
/// **Lifetime matters.** The screen exists only while this object does.
/// Releasing it disconnects the display, windows on it move elsewhere, and the
/// desktop rearranges. A process that creates one and exits leaves nothing
/// behind.
public final class VirtualDisplay {
    /// What a virtual display should look like to macOS.
    public struct Specification: Sendable, Codable, Equatable {
        public var name: String
        /// Logical sizes to offer. With `hiDPI` on, each also gets a 2x
        /// backing store.
        public var resolutions: [Resolution]
        public var refreshRates: [Int]
        public var hiDPI: Bool
        /// Physical diagonal in inches. This is not cosmetic: macOS divides
        /// pixels by physical size to get DPI, and uses DPI to decide whether
        /// a display deserves HiDPI treatment. A small diagonal at a high
        /// resolution is what makes a virtual screen "Retina".
        public var diagonalInches: Double
        public var vendorID: UInt32
        public var productID: UInt32
        public var serialNumber: UInt32
        /// Allow backing stores past 8192 px per side, up to 16384.
        /// Off by default: the window server allocates for the maximum, so a
        /// needlessly large cap costs real memory.
        public var allow16K: Bool

        public struct Resolution: Sendable, Equatable, Codable {
            public var width: Int
            public var height: Int
            public init(width: Int, height: Int) {
                self.width = width
                self.height = height
            }
        }

        public init(
            name: String = "Awesome Virtual Display",
            resolutions: [Resolution] = [Resolution(width: 1920, height: 1080)],
            refreshRates: [Int] = [60],
            hiDPI: Bool = true,
            diagonalInches: Double = 27,
            vendorID: UInt32 = 0xAD00,
            productID: UInt32 = 0x0001,
            serialNumber: UInt32 = 1,
            allow16K: Bool = false
        ) {
            self.name = name
            self.resolutions = resolutions
            self.refreshRates = refreshRates
            self.hiDPI = hiDPI
            self.diagonalInches = diagonalInches
            self.vendorID = vendorID
            self.productID = productID
            self.serialNumber = serialNumber
            self.allow16K = allow16K
        }
    }

    /// Largest backing store per side the window server will accept.
    public static let maximumBackingSize = 8192
    public static let maximumBackingSize16K = 16384

    public let specification: Specification
    public let displayID: CGDirectDisplayID

    private let display: CGVirtualDisplay
    /// Held so the settings object outlives the apply call.
    private let settings: CGVirtualDisplaySettings

    public static var isSupported: Bool { ADPrivateClassesAvailable() }

    /// Create the display and bring it online.
    ///
    /// - Parameter onDisconnect: called when macOS tears the display down for
    ///   its own reasons, on the queue the descriptor was given.
    public init(_ specification: Specification, onDisconnect: (() -> Void)? = nil) throws {
        guard Self.isSupported else { throw DisplayError.virtualDisplayUnavailable }
        guard !specification.resolutions.isEmpty else {
            throw DisplayError.invalidArgument("a virtual display needs at least one resolution")
        }
        guard !specification.refreshRates.isEmpty else {
            throw DisplayError.invalidArgument("a virtual display needs at least one refresh rate")
        }

        let backing = try Self.backingSize(for: specification)

        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = DispatchQueue.global(qos: .userInteractive)
        descriptor.name = specification.name
        descriptor.maxPixelsWide = UInt32(backing.width)
        descriptor.maxPixelsHigh = UInt32(backing.height)
        descriptor.sizeInMillimeters = Self.physicalSize(
            diagonalInches: specification.diagonalInches, pixelWidth: backing.width,
            pixelHeight: backing.height)
        descriptor.vendorID = specification.vendorID
        descriptor.productID = specification.productID
        descriptor.serialNum = specification.serialNumber
        if let onDisconnect {
            descriptor.terminationHandler = { _, _ in onDisconnect() }
        }

        guard let display = CGVirtualDisplay(descriptor: descriptor) else {
            throw DisplayError.apiFailure(
                call: "CGVirtualDisplay.initWithDescriptor:", status: -1)
        }

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = specification.hiDPI ? 1 : 0
        settings.modes = specification.resolutions.flatMap { resolution in
            specification.refreshRates.map { rate in
                CGVirtualDisplayMode(
                    width: UInt(resolution.width), height: UInt(resolution.height),
                    refreshRate: Double(rate))
            }
        }

        guard display.apply(settings) else {
            throw DisplayError.apiFailure(call: "CGVirtualDisplay.applySettings:", status: -1)
        }

        self.specification = specification
        self.display = display
        self.settings = settings
        self.displayID = display.displayID
    }

    /// The backing store the descriptor has to reserve.
    ///
    /// It must cover the largest mode at its real pixel size, so HiDPI doubles
    /// it. The window server refuses anything past the cap, and quietly
    /// produces a display with no usable modes rather than an error -- so the
    /// check happens here, where it can say what went wrong.
    public static func backingSize(for specification: Specification) throws -> (
        width: Int, height: Int
    ) {
        let scale = specification.hiDPI ? 2 : 1
        let width = (specification.resolutions.map(\.width).max() ?? 0) * scale
        let height = (specification.resolutions.map(\.height).max() ?? 0) * scale

        let cap = specification.allow16K ? maximumBackingSize16K : maximumBackingSize
        guard width <= cap, height <= cap else {
            let hint =
                specification.allow16K
                ? "" : " -- pass allow16K to raise the cap to \(maximumBackingSize16K)"
            throw DisplayError.invalidArgument(
                "backing store \(width)x\(height) exceeds the \(cap) px limit\(hint)")
        }
        guard width > 0, height > 0 else {
            throw DisplayError.invalidArgument("resolutions must be positive")
        }
        return (width, height)
    }

    /// Physical size that produces the requested diagonal at this pixel count.
    ///
    /// Millimetres per pixel is the diagonal in millimetres divided by the
    /// diagonal in pixels; the panel dimensions follow from that.
    static func physicalSize(diagonalInches: Double, pixelWidth: Int, pixelHeight: Int) -> CGSize {
        let diagonalPixels = (Double(pixelWidth) * Double(pixelWidth)
            + Double(pixelHeight) * Double(pixelHeight)).squareRoot()
        guard diagonalPixels > 0 else { return .zero }
        let millimetresPerPixel = diagonalInches * 25.4 / diagonalPixels
        return CGSize(
            width: millimetresPerPixel * Double(pixelWidth),
            height: millimetresPerPixel * Double(pixelHeight))
    }

    /// Live information about the display macOS created for us.
    public var info: DisplayInfo { DisplayInfo(display: displayID) }
}
