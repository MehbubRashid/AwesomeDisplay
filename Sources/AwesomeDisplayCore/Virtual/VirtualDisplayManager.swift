import CAwesomeDisplay
import CoreGraphics
import Foundation

/// A virtual display someone configured, connected or not.
///
/// The distinction between a *definition* and a *connection* is the whole
/// point. A virtual display only exists while a process holds it, so without
/// somewhere to write down what you wanted, "turn my 4K dummy back on" means
/// configuring it from scratch every time.
public struct VirtualDisplayDefinition: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var specification: VirtualDisplay.Specification
    /// Whether this should be connected. Persisted, so a display that was on
    /// comes back the next time something is running to hold it.
    public var isEnabled: Bool

    public var name: String { specification.name }

    public init(
        id: UUID = UUID(), specification: VirtualDisplay.Specification, isEnabled: Bool = true
    ) {
        self.id = id
        self.specification = specification
        self.isEnabled = isEnabled
    }

    /// `3840×2160 @2x, 60 Hz`, for a one-line summary.
    public var summary: String {
        var parts = specification.resolutions.map { "\($0.width)×\($0.height)" }
        if specification.hiDPI, !parts.isEmpty { parts[0] += " @2x" }
        if let rate = specification.refreshRates.first { parts.append("\(rate) Hz") }
        return parts.joined(separator: ", ")
    }
}

/// Owns the virtual displays this process created, and remembers the ones it
/// has been asked to keep.
///
/// Two responsibilities that have to live together:
///
/// * **Lifetime.** A `CGVirtualDisplay` disconnects the moment it is released,
///   so something has to hold the strong reference. Scattering those through
///   call sites is how a display vanishes for no visible reason.
/// * **Persistence.** The saved definitions outlive the process. Enabling one
///   in a resident app means it comes back after a reboot; enabling one from a
///   command that then exits means it comes back when something resident next
///   reconciles.
public final class VirtualDisplayManager {
    public static let shared = VirtualDisplayManager()

    /// Posted when the saved set changes, so another process holding displays
    /// can reconcile. Editing a preference does not otherwise tell anybody.
    public static let didChangeNotification = Notification.Name(
        "pro.awesomedisplay.virtualDisplaysChanged")

    private static let storageKey = "virtualDisplays"

    private let lock = NSLock()
    private let store: UserDefaults
    private var definitions: [VirtualDisplayDefinition] = []
    private var live: [UUID: VirtualDisplay] = [:]

    public init(store: UserDefaults = .awesomeDisplayShared) {
        self.store = store
        self.definitions = Self.load(from: store)
    }

    public static var isSupported: Bool { VirtualDisplay.isSupported }

    // MARK: Definitions

    /// Every saved definition, in the order they were added.
    public var saved: [VirtualDisplayDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return definitions
    }

    public func definition(id: UUID) -> VirtualDisplayDefinition? {
        saved.first { $0.id == id }
    }

    /// Save a new definition.
    ///
    /// The identity is fixed here rather than at connect time. A virtual
    /// display that comes back with a different serial is a *different*
    /// display as far as macOS is concerned, which loses its position in the
    /// arrangement and any per-display settings keyed to it.
    @discardableResult
    public func add(
        _ specification: VirtualDisplay.Specification, enabled: Bool = true
    ) throws -> VirtualDisplayDefinition {
        var specification = specification
        if specification.serialNumber <= 1 {
            specification.serialNumber = UInt32.random(in: 2...UInt32.max)
        }
        let definition = VirtualDisplayDefinition(
            specification: specification, isEnabled: enabled)

        lock.lock()
        definitions.append(definition)
        persistLocked()
        lock.unlock()

        if enabled { try connect(definition) }
        notify()
        return definition
    }

    /// Forget a definition, disconnecting it first if it is up.
    public func remove(id: UUID) {
        lock.lock()
        live.removeValue(forKey: id)
        definitions.removeAll { $0.id == id }
        persistLocked()
        lock.unlock()
        notify()
    }

    /// Rename or reconfigure a saved definition.
    ///
    /// A connected display is torn down and rebuilt, because a
    /// `CGVirtualDisplay`'s descriptor is fixed once created.
    public func update(id: UUID, specification: VirtualDisplay.Specification) throws {
        lock.lock()
        guard let index = definitions.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let wasConnected = live[id] != nil
        definitions[index].specification = specification
        let definition = definitions[index]
        live.removeValue(forKey: id)
        persistLocked()
        lock.unlock()

        if wasConnected { try connect(definition) }
        notify()
    }

    // MARK: Enabling

    /// Connect or disconnect a saved display.
    public func setEnabled(_ enabled: Bool, for id: UUID) throws {
        lock.lock()
        guard let index = definitions.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        definitions[index].isEnabled = enabled
        let definition = definitions[index]
        if !enabled { live.removeValue(forKey: id) }
        persistLocked()
        lock.unlock()

        if enabled { try connect(definition) }
        notify()
    }

    public func isConnected(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return live[id] != nil
    }

    /// The display ID macOS gave a connected definition.
    public func displayID(for id: UUID) -> CGDirectDisplayID? {
        lock.lock()
        defer { lock.unlock() }
        return live[id]?.displayID
    }

    /// Which saved definition a live display belongs to, if any.
    public func definition(forDisplayID displayID: CGDirectDisplayID)
        -> VirtualDisplayDefinition?
    {
        lock.lock()
        let match = live.first { $0.value.displayID == displayID }?.key
        lock.unlock()
        guard let match else { return nil }
        return definition(id: match)
    }

    /// Bring up everything marked enabled that is not already up.
    ///
    /// Call on launch, and again whenever the saved set changes elsewhere.
    /// Returns the failures rather than throwing, so one display that cannot
    /// be created does not stop the rest.
    @discardableResult
    public func reconcile() -> [(definition: VirtualDisplayDefinition, error: Error)] {
        var failures: [(VirtualDisplayDefinition, Error)] = []
        let definitions = saved

        // Drop anything still held whose definition has gone. Without this a
        // display removed in another process stays on screen, owned by us and
        // described by nothing -- unremovable except by quitting.
        let known = Set(definitions.map(\.id))
        lock.lock()
        for id in live.keys where !known.contains(id) { live.removeValue(forKey: id) }
        lock.unlock()

        for definition in definitions {
            let isUp = isConnected(id: definition.id)
            if definition.isEnabled, !isUp {
                do { try connect(definition) } catch { failures.append((definition, error)) }
            } else if !definition.isEnabled, isUp {
                lock.lock()
                live.removeValue(forKey: definition.id)
                lock.unlock()
            }
        }
        return failures
    }

    /// Drop every connection this process holds, leaving the saved set alone.
    public func disconnectAll() {
        lock.lock()
        live.removeAll()
        lock.unlock()
    }

    // MARK: Connecting

    private func connect(_ definition: VirtualDisplayDefinition) throws {
        let display = try VirtualDisplay(definition.specification) { [weak self] in
            // macOS tore it down on its own; stop claiming we still have it.
            guard let self else { return }
            lock.lock()
            live.removeValue(forKey: definition.id)
            lock.unlock()
        }
        lock.lock()
        live[definition.id] = display
        lock.unlock()
    }

    // MARK: Storage

    /// Must hold `lock`.
    private func persistLocked() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(definitions) else { return }
        store.set(data, forKey: Self.storageKey)
    }

    private static func load(from store: UserDefaults) -> [VirtualDisplayDefinition] {
        guard let data = store.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([VirtualDisplayDefinition].self, from: data)) ?? []
    }

    /// Re-read the saved set after another process changed it.
    public func reloadFromStorage() {
        lock.lock()
        definitions = Self.load(from: store)
        lock.unlock()
    }

    private func notify() {
        DistributedNotificationCenter.default().postNotificationName(
            Self.didChangeNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    // MARK: Inspection

    /// Virtual displays this process is holding.
    public var connected: [VirtualDisplay] {
        lock.lock()
        defer { lock.unlock() }
        return Array(live.values)
    }

    /// Every virtual display macOS reports, including ones created by other
    /// processes such as screen sharing or another display utility.
    public static func allVirtualDisplays() -> [DisplayInfo] {
        DisplayRegistry.displays().filter(\.isVirtual)
    }
}
