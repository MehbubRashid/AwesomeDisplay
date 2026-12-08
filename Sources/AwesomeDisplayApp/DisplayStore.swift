import AwesomeDisplayCore
import Combine
import CoreGraphics
import SwiftUI

/// What the popover needs to know about one display.
struct DisplayEntry: Identifiable {
    let info: DisplayInfo
    var id: CGDirectDisplayID { info.id }

    /// 0...1, or `nil` when the display has no readable brightness.
    var brightness: Double?
    /// The slider position is a placeholder, not something the display told
    /// us. True for a write-only monitor nothing has set yet: it has a real
    /// brightness, but no way to report it.
    var brightnessIsUnknown = false
    /// `nil` until the mechanism has been worked out, which needs I/O.
    var mechanism: BrightnessController.Mechanism?
    var modes: [DisplayMode] = []
    var currentModeIndex: Int?
    /// This app is holding a HiDPI mirror for the display.
    var isHiDPIActive = false
    /// Set when this display is one of our saved virtual displays, so its row
    /// can carry the switch that turns it off.
    var virtualDefinitionID: UUID?

    var isHiDPICandidate: Bool { HiDPIEnabler.isCandidate(info) }
    var supportsBrightness: Bool { mechanism != nil }

    /// Modes worth offering in a picker: valid, distinct, and sorted the way
    /// someone scanning a list expects.
    var selectableModes: [DisplayMode] {
        var seen = Set<String>()
        return modes
            .filter(\.isValid)
            .filter { seen.insert("\($0.width)x\($0.height)@\($0.refreshRate)@\($0.scale)").inserted }
            .sorted {
                ($0.width, $0.height, $0.refreshRate) > ($1.width, $1.height, $1.refreshRate)
            }
    }
}

/// The app's single source of truth about the displays.
///
/// Three things make this more than a cache:
///
/// * **Opening a brightness controller is slow.** Working out whether a
///   display answers DDC takes a round trip with retries, and on a display
///   that never answers it takes the full timeout. Doing that on every
///   popover open would make the app feel broken, so controllers are built
///   once in the background and kept.
/// * **Effects live as long as this object.** Gamma tables and virtual
///   displays are owned by the process, so the store holds them.
/// * **Displays change underneath us.** A dock disconnecting reassigns
///   display IDs, so the store rebuilds from a CoreGraphics callback rather
///   than trusting what it last saw.
@MainActor
final class DisplayStore: ObservableObject {
    @Published private(set) var entries: [DisplayEntry] = []
    @Published private(set) var isLoadingMechanisms = false

    @Published private(set) var nightShift: ColorModes.NightShift?
    @Published private(set) var isTrueToneOn: Bool?
    @Published var colorMode: Framebuffer.RemapMode = .normal

    /// Most recent failure, shown inline rather than in an alert: a monitor
    /// refusing a DDC write is routine, not exceptional.
    @Published var problem: String?

    private var brightnessControllers: [CGDirectDisplayID: BrightnessController] = [:]
    private var hiDPIEnablers: [CGDirectDisplayID: HiDPIEnabler] = [:]
    /// The process-wide manager, so a display enabled from the CLI and one
    /// enabled here are the same display rather than two.
    private let virtualDisplays = VirtualDisplayManager.shared
    @Published private(set) var virtualDefinitions: [VirtualDisplayDefinition] = []
    private var virtualChangeObserver: Any?
    private let brightnessWriter = BrightnessWriter()

    /// "Lid closed" mode. Owned here so it lives as long as the app and can
    /// report into the same problem banner as everything else.
    let lidMode: LidHeadlessMode

    private var reconfigurationObserver: AnyCancellable?
    private var refreshTimer: Timer?
    /// The in-flight mechanism probe. Opening the popover calls `reload`, and
    /// so does every display reconfiguration, so without a single owned task
    /// two probes overlap: the first finishes, clears the loading flag, and
    /// the half-populated entries from the second read as "no brightness
    /// control" rather than "still working it out".
    private var loadTask: Task<Void, Never>?

    init() {
        lidMode = LidHeadlessMode()
        reconcileVirtualDisplays()
        lidMode.reportProblem = { [weak self] error in self?.report(error) }
        DisplayReconfiguration.start()

        // Another process editing the saved set only reaches us through a
        // notification; a preference changing underneath is silent.
        virtualChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: VirtualDisplayManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileVirtualDisplays() }
        }

        reconfigurationObserver = NotificationCenter.default
            .publisher(for: DisplayReconfiguration.didChange)
            .receive(on: RunLoop.main)
            // Several callbacks arrive for one topology change; rebuilding
            // once after they settle avoids thrashing the DDC probes.
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
    }

    // MARK: Loading

    /// Rebuild the display list, then fill in mechanisms in the background.
    func reload() {
        // Display names come from NSScreen, which is main-thread-only and
        // goes stale when displays come and go. This is the main actor, so
        // this is the right moment to rebuild that map.
        ScreenNames.refresh()

        let known = brightnessControllers
        entries = DisplayRegistry.displays().map { info in
            DisplayEntry(
                info: info,
                brightness: nil,
                mechanism: known[info.id]?.mechanism,
                modes: (try? DisplayModes.all(for: info.id)) ?? [],
                currentModeIndex: (try? SkyLight.currentDisplayModeIndex(for: info.id)),
                isHiDPIActive: hiDPIEnablers[info.id] != nil,
                virtualDefinitionID: virtualDisplays.definition(forDisplayID: info.id)?.id)
        }

        // Drop controllers for displays that went away, so a reconnected
        // display is probed again rather than reusing a dead service handle.
        let live = Set(entries.map(\.id))
        brightnessControllers = brightnessControllers.filter { live.contains($0.key) }

        refreshColorState()

        loadTask?.cancel()
        loadTask = Task { [weak self] in await self?.loadMechanisms() }
    }

    /// Work out each display's brightness mechanism off the main thread.
    private func loadMechanisms() async {
        isLoadingMechanisms = true
        defer {
            // Only the task that is still current may clear the flag.
            if !Task.isCancelled { isLoadingMechanisms = false }
        }

        for entry in entries {
            if Task.isCancelled { return }
            let id = entry.id

            let controller: BrightnessController
            if let existing = brightnessControllers[id] {
                controller = existing
            } else {
                let info = entry.info
                let probe = Task.detached(priority: .userInitiated) {
                    try? BrightnessController.open(for: info)
                }
                guard let opened = await probe.value else { continue }
                if Task.isCancelled { return }
                brightnessControllers[id] = opened
                controller = opened
            }

            let read = Task.detached(priority: .userInitiated) {
                (try? controller.brightness()) ?? nil
            }
            let level = await read.value
            if Task.isCancelled { return }

            update(id) {
                $0.mechanism = controller.mechanism
                if level == nil, controller.mechanism.isHardware {
                    // A write-only display has a real brightness it will not
                    // report. Centre the slider so there is something to grab;
                    // the first drag makes the value true.
                    $0.brightness = 0.5
                    $0.brightnessIsUnknown = true
                } else {
                    $0.brightness = level
                    $0.brightnessIsUnknown = false
                }
            }
        }
    }

    /// Re-read values that something else may have changed -- the brightness
    /// keys, or System Settings.
    func refreshValues() {
        for entry in entries {
            guard let controller = brightnessControllers[entry.id] else { continue }
            // Only the fast path: re-probing DDC on a timer would keep the
            // bus permanently busy.
            guard controller.mechanism == .displayServices else { continue }
            update(entry.id) { $0.brightness = (try? controller.brightness()) ?? nil }
        }
        refreshColorState()
    }

    func startPolling() {
        refreshValues()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshValues() }
        }
    }

    func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func refreshColorState() {
        nightShift = ColorModes.nightShift()
        isTrueToneOn = ColorModes.isTrueToneEnabled()
    }

    private func update(_ id: CGDirectDisplayID, _ change: (inout DisplayEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }

    // MARK: Brightness

    /// Binding for a display's brightness slider.
    ///
    /// The displayed value updates immediately and the hardware write is
    /// coalesced, so dragging stays smooth even on a monitor that takes 40 ms
    /// to acknowledge each change.
    func brightnessBinding(for id: CGDirectDisplayID) -> Binding<Double> {
        Binding(
            get: { [weak self] in
                self?.entries.first(where: { $0.id == id })?.brightness ?? 0
            },
            set: { [weak self] value in
                guard let self else { return }
                update(id) {
                    $0.brightness = value
                    $0.brightnessIsUnknown = false
                }
                guard let controller = brightnessControllers[id] else { return }
                brightnessWriter.write(value, using: controller) { [weak self] error in
                    Task { @MainActor in self?.report(error) }
                }
            })
    }

    func mechanism(for id: CGDirectDisplayID) -> BrightnessController.Mechanism? {
        entries.first(where: { $0.id == id })?.mechanism
    }

    // MARK: Modes

    func apply(modeIndex: Int, to id: CGDirectDisplayID) {
        do {
            try DisplayModes.apply(modeIndex: modeIndex, to: id)
            // The window server renumbers modes after a change, so reread
            // rather than assuming the index still means the same thing.
            update(id) {
                $0.modes = (try? DisplayModes.all(for: id)) ?? $0.modes
                $0.currentModeIndex = (try? SkyLight.currentDisplayModeIndex(for: id))
            }
        } catch {
            report(error)
        }
    }

    func setRotation(_ degrees: Int, for id: CGDirectDisplayID) {
        do {
            try SkyLight.setRotation(degrees, for: id)
            reload()
        } catch {
            report(error)
        }
    }

    // MARK: HiDPI

    /// Turn a HiDPI mirror on or off for a display.
    ///
    /// The enabler is kept here because the mirror only exists while the
    /// virtual display behind it does.
    func setHiDPI(_ enabled: Bool, for id: CGDirectDisplayID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }

        if enabled {
            guard hiDPIEnablers[id] == nil else { return }
            do {
                hiDPIEnablers[id] = try HiDPIEnabler(target: entry.info)
                update(id) { $0.isHiDPIActive = true }
            } catch {
                report(error)
            }
        } else {
            hiDPIEnablers[id]?.stop()
            hiDPIEnablers[id] = nil
            update(id) { $0.isHiDPIActive = false }
        }
        // The topology changed either way; let the debounced reload catch up.
    }

    // MARK: Colour

    func setNightShift(enabled: Bool) {
        do {
            try ColorModes.setNightShift(enabled: enabled)
            refreshColorState()
        } catch {
            report(error)
        }
    }

    func setNightShift(strength: Double) {
        do {
            try ColorModes.setNightShift(strength: Float(strength))
            refreshColorState()
        } catch {
            report(error)
        }
    }

    func setTrueTone(enabled: Bool) {
        do {
            try ColorModes.setTrueTone(enabled: enabled)
            refreshColorState()
        } catch {
            report(error)
        }
    }

    func setColorMode(_ mode: Framebuffer.RemapMode) {
        do {
            try Framebuffer.setRemapMode(mode)
            colorMode = mode
        } catch {
            report(error)
        }
    }

    // MARK: Virtual displays

    /// Connect everything marked enabled, and adopt anything another process
    /// saved. Called on launch and whenever the saved set changes.
    func reconcileVirtualDisplays() {
        virtualDisplays.reloadFromStorage()
        for failure in virtualDisplays.reconcile() {
            report(failure.error)
        }
        virtualDefinitions = virtualDisplays.saved
        reload()
    }

    func addVirtualDisplay(_ specification: VirtualDisplay.Specification) {
        do {
            try virtualDisplays.add(specification)
            virtualDefinitions = virtualDisplays.saved
            reload()
        } catch {
            report(error)
        }
    }

    func setVirtualDisplayEnabled(_ enabled: Bool, for id: UUID) {
        do {
            try virtualDisplays.setEnabled(enabled, for: id)
        } catch {
            report(error)
        }
        // Refresh either way: a failure to connect still leaves the saved
        // flag changed, and the UI must not show a switch that lies.
        virtualDefinitions = virtualDisplays.saved
        reload()
    }

    func removeVirtualDisplay(definitionID: UUID) {
        virtualDisplays.remove(id: definitionID)
        virtualDefinitions = virtualDisplays.saved
        reload()
    }

    /// Saved virtual displays that are not connected, and so have no display
    /// row of their own. They still need somewhere to live, because a switch
    /// you cannot find is a switch you cannot turn back on.
    var offlineVirtualDefinitions: [VirtualDisplayDefinition] {
        virtualDefinitions.filter { !isConnected(definitionID: $0.id) }
    }

    func displayID(forDefinition id: UUID) -> CGDirectDisplayID? {
        virtualDisplays.displayID(for: id)
    }

    func isConnected(definitionID: UUID) -> Bool {
        virtualDisplays.isConnected(id: definitionID)
    }

    /// The saved definition a live display belongs to, if this app owns it.
    func definition(forDisplayID id: CGDirectDisplayID) -> VirtualDisplayDefinition? {
        virtualDisplays.definition(forDisplayID: id)
    }

    // MARK: Arrangement

    func saveArrangement(named name: String) {
        do {
            try DisplayArrangement.save(DisplayArrangement.capture(), named: name)
        } catch {
            report(error)
        }
    }

    func savedArrangements() -> [String] {
        ((try? DisplayArrangement.load()) ?? [:]).keys.sorted()
    }

    func restoreArrangement(named name: String) {
        do {
            guard let snapshot = try DisplayArrangement.load()[name] else { return }
            try DisplayArrangement.restore(snapshot)
            reload()
        } catch {
            report(error)
        }
    }

    // MARK: Errors

    private func report(_ error: Error) {
        problem = (error as? DisplayError)?.description ?? error.localizedDescription
        // Clear it on its own: a stale message about a monitor the user has
        // since unplugged is worse than no message.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if problem != nil { problem = nil }
        }
    }
}

/// Coalesces brightness writes.
///
/// A slider drag produces dozens of values a second. DDC takes tens of
/// milliseconds per write and the bus is serial, so writing all of them would
/// fall further and further behind the user's finger. Only the newest value
/// matters, so intermediate ones are dropped.
private final class BrightnessWriter {
    private let queue = DispatchQueue(label: "pro.awesomedisplay.brightness", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: Double?
    private var isWriting = false

    func write(
        _ value: Double, using controller: BrightnessController,
        onError: @escaping (Error) -> Void
    ) {
        lock.lock()
        pending = value
        let shouldStart = !isWriting
        if shouldStart { isWriting = true }
        lock.unlock()

        guard shouldStart else { return }
        queue.async { [weak self] in self?.drain(controller, onError: onError) }
    }

    private func drain(_ controller: BrightnessController, onError: @escaping (Error) -> Void) {
        while true {
            lock.lock()
            guard let next = pending else {
                isWriting = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()

            do {
                try controller.setBrightness(next)
            } catch {
                onError(error)
            }
        }
    }
}

/// A file-level constant rather than a static member: the callback below is a
/// bare C function pointer, and a closure that reads a type's static property
/// counts as capturing context, which such a pointer cannot carry.
private let displaysDidChangeNotification = Notification.Name(
    "pro.awesomedisplay.displaysDidChange")

/// Bridges CoreGraphics' display reconfiguration callback to a notification.
///
/// The callback takes no context pointer we can usefully own, so routing it
/// through `NotificationCenter` is simpler and safer than smuggling an
/// unmanaged reference to the store through `userInfo`.
enum DisplayReconfiguration {
    static var didChange: Notification.Name { displaysDidChangeNotification }

    private static var isRegistered = false

    static func start() {
        guard !isRegistered else { return }
        isRegistered = true
        CGDisplayRegisterReconfigurationCallback(
            { _, flags, _ in
                // Ignore the "about to change" half of each pair; acting on it
                // would read the old topology.
                guard !flags.contains(.beginConfigurationFlag) else { return }
                NotificationCenter.default.post(
                    name: displaysDidChangeNotification, object: nil)
            }, nil)
    }
}
