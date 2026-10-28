import Darwin
import Foundation

/// A framework we reach into for symbols that have no public header.
///
/// Private symbols are resolved with `dlsym` rather than declared with
/// `@_silgen_name`. The difference matters: a `@_silgen_name` declaration for a
/// symbol Apple removed makes the whole process fail to launch, while a `dlsym`
/// miss is just `nil`. Every feature that needs a private symbol can therefore
/// report itself as unavailable instead of taking the app down with it, and
/// `awesomedisplay doctor` can tell you exactly what this macOS build still has.
public struct PrivateFramework: Hashable, Sendable {
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    /// Symbols already in the process image (CoreGraphics, IOKit and friends
    /// pull SkyLight and IOAVService in for us).
    public static let global = PrivateFramework(name: "<global>", path: "")

    public static let skyLight = PrivateFramework(
        name: "SkyLight",
        path: "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight")

    public static let displayServices = PrivateFramework(
        name: "DisplayServices",
        path: "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices")

    public static let coreBrightness = PrivateFramework(
        name: "CoreBrightness",
        path: "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness")

    public static let ioMobileFramebuffer = PrivateFramework(
        name: "IOMobileFramebuffer",
        path:
            "/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer")

    public static let osd = PrivateFramework(
        name: "OSD",
        path: "/System/Library/PrivateFrameworks/OSD.framework/OSD")

    public static let coreDisplay = PrivateFramework(
        name: "CoreDisplay",
        path: "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay")

    public static let sidecarCore = PrivateFramework(
        name: "SidecarCore",
        path: "/System/Library/PrivateFrameworks/SidecarCore.framework/SidecarCore")
}

/// Loads frameworks on demand and caches the `dlopen` handles.
enum DynamicLoader {
    private static let lock = NSLock()
    private static var handles: [String: UnsafeMutableRawPointer?] = [:]

    /// `dlopen` handle for `framework`, or `nil` when the framework is gone.
    /// `RTLD_DEFAULT` is returned for `.global`, which searches every image
    /// already loaded into the process.
    static func handle(for framework: PrivateFramework) -> UnsafeMutableRawPointer? {
        if framework == .global { return UnsafeMutableRawPointer(bitPattern: -2) }  // RTLD_DEFAULT

        lock.lock()
        defer { lock.unlock() }

        if let cached = handles[framework.path] { return cached }
        let handle = dlopen(framework.path, RTLD_LAZY | RTLD_LOCAL)
        handles[framework.path] = handle
        return handle
    }

    static func address(of symbol: String, in framework: PrivateFramework) -> UnsafeMutableRawPointer?
    {
        guard let handle = handle(for: framework) else { return nil }
        if let found = dlsym(handle, symbol) { return found }
        // Some symbols live in a different image than the one that advertises
        // them; fall back to a process-wide search before giving up.
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol)
    }
}

/// A lazily resolved private function.
///
/// Declare the C signature as the generic parameter and read `.function` to get
/// it, or `callAsFunction`-style helpers on the API wrappers. Resolution happens
/// once and is cached, including the failure.
public final class PrivateSymbol<Signature> {
    public let name: String
    public let framework: PrivateFramework

    private let lock = NSLock()
    private var resolved = false
    private var cached: Signature?

    public init(_ name: String, in framework: PrivateFramework) {
        self.name = name
        self.framework = framework
    }

    /// The function, or `nil` if this macOS build no longer exports it.
    public var function: Signature? {
        lock.lock()
        defer { lock.unlock() }
        if resolved { return cached }
        resolved = true
        if let address = DynamicLoader.address(of: name, in: framework) {
            cached = unsafeBitCast(address, to: Signature.self)
        }
        return cached
    }

    public var isAvailable: Bool { function != nil }

    /// The function, or a thrown `DisplayError.symbolUnavailable`.
    public func require() throws -> Signature {
        guard let function else {
            throw DisplayError.symbolUnavailable(name: name, framework: framework.name)
        }
        return function
    }
}

/// Everything `doctor` needs to describe one symbol.
public struct SymbolProbe: Sendable {
    public let name: String
    public let framework: String
    public let isAvailable: Bool
    /// What breaks when this symbol is missing.
    public let usedFor: String
}

/// A type that can list the private symbols it depends on, so availability is
/// reportable without calling anything.
public protocol SymbolProbing {
    static var probes: [SymbolProbe] { get }
}
