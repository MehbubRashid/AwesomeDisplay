import AppKit
import AwesomeDisplayCore
import CoreGraphics
import IOKit.pwr_mgt
import SwiftUI
import os

/// What lid mode decided and when, to read next to WindowServer's log:
/// `log show --predicate 'subsystem == "pro.awesomedisplay.AwesomeDisplay"'`.
private let logger = Logger(subsystem: "pro.awesomedisplay.AwesomeDisplay", category: "lid-mode")

/// "Lid closed" mode: close the lid and the external displays go dark, while a
/// hidden virtual screen keeps a desktop alive for remote access.
///
/// The problem it solves: a Mac used as an always-on server with an external
/// monitor. macOS's own clamshell mode keeps the monitor lit all night, and
/// putting the display to sleep instead leaves nothing for Jump Desktop,
/// Screen Sharing or an automation tool to draw into. Here the monitor is
/// switched off in software (it gets no signal and drops into standby) and a
/// virtual display of the same size takes its place.
///
/// Safety comes from three choices:
///
/// * The monitor is turned off with `.forAppOnly`, so if this app quits or
///   crashes macOS turns it back on by itself. A dark monitor cannot outlive
///   the process that darkened it.
/// * The monitor is only turned off once the virtual screen is confirmed to be
///   part of the desktop, so there is never a moment with no display at all.
/// * A monitor unplugged while it is off cannot be turned back on, yet macOS
///   keeps it off once it is plugged in again. So it is watched for, and
///   turned on as soon as it is back. With the lid still closed it is then
///   switched off again, cleanly: back from a power cut with no picture, a
///   monitor keeps lighting up every few seconds looking for one.
@MainActor
final class LidHeadlessMode: ObservableObject {
    private static let enabledKey = "lidHeadlessMode"

    /// The user's switch.
    @Published private(set) var isEnabled: Bool
    /// The lid is closed and the hidden screen is standing in for the
    /// external displays right now.
    @Published private(set) var isEngaged = false

    /// Where failures go; the store shows them in its banner.
    var reportProblem: ((Error) -> Void)?

    private let defaults: UserDefaults
    private var timer: Timer?
    private var lastLidClosed: Bool?
    /// Active external monitors at the last tick, so plugging one in while
    /// the lid is already closed is noticed too.
    private var lastExternalCount = 0
    private var transition: Task<Void, Never>?
    /// Bumped on every engage and disengage, so a late callback from an
    /// earlier attempt can tell it is stale and leave the current one alone.
    private var generation = 0

    /// The hidden screen. A `VirtualDisplay` exists only while it is held, so
    /// dropping this reference is what removes it.
    private var standIn: VirtualDisplay? {
        didSet { if standIn == nil { standInToken = nil } }
    }
    /// Names the current hidden screen, so a teardown callback can tell
    /// whether it is about that screen or one this mode already dropped.
    private var standInToken: UUID?
    /// The last hidden screen's shape, for bringing one back while no
    /// monitor is on to take the size from.
    private var lastStandInSpecification: VirtualDisplay.Specification?
    /// External displays this mode turned off, to turn back on later.
    private var turnedOff: [DisplayInfo] = []
    /// Notices those monitors being unplugged, which CoreGraphics cannot.
    private var unplugWatch: DisplayHardware.UnplugWatch?
    /// Monitors turned back on but not yet seen on. One that was unplugged at
    /// the time stays here until it is plugged in again.
    private var leftOff = DisplayHardware.LeftOff()

    init(defaults: UserDefaults = .awesomeDisplayShared) {
        self.defaults = defaults
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)

        // Polling rather than an IOKit interest notification: the lid state is
        // one registry read, and a 2 s delay before the monitor goes dark is
        // not something anyone will notice.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // `.common` so it keeps firing while a menu or the popover is tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // Launching with the lid already closed (say, after a restart) should
        // still darken the monitor, so check once straight away.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    // MARK: The switch

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            if Clamshell.isClosed() == true { engage() }
        } else {
            disengage()
        }
    }

    // MARK: Lid tracking

    private func poll() {
        guard let closed = Clamshell.isClosed() else { return }
        let lidChanged = closed != lastLidClosed
        lastLidClosed = closed
        // Moving the lid wakes or sleeps the displays, so a monitor still
        // waiting to be turned on deserves fresh tries.
        if lidChanged { leftOff.resetTries() }

        // Whatever the lid is doing: a monitor this mode left dark has to be
        // brought back once it is plugged in again.
        bringBackReturnedMonitors(lidClosed: closed)

        guard closed else {
            if lidChanged { disengage() }
            lastExternalCount = 0
            return
        }

        // The monitor was unplugged while the lid was closed. There is nothing
        // left to stand in for, and keeping the hidden screen would only keep
        // a Mac in a bag from sleeping, so step aside and let macOS decide.
        //
        // CoreGraphics cannot see this happen: a monitor this mode turned off
        // has already left its online list, just as an unplugged one does, so
        // asking it undoes the mode on the very next tick. IOKit still lists
        // a monitor that is merely off, so the question goes there.
        if isEngaged {
            switch unplugWatch?.read(attached: DisplayHardware.attachedExternalMonitors()) {
            case .unplugged?:
                logger.notice("Monitors gone: stepping aside")
                restore()
            case .cameBack?:
                // Gone for a moment and back: its power blinked, say. It comes
                // back with no picture and, given none, keeps lighting up
                // looking for one. So turn it on and switch it off again,
                // keeping the hidden screen so the displays stay awake.
                logger.notice("Monitor blinked: turning it on and off again")
                let returning = turnedOff.map(\.id)
                restore(keepingStandIn: true)
                engage(turningOnFirst: returning)
            case .unchanged?, nil:
                break
            }
        }

        // Act on changes only -- the lid closing, or a monitor appearing while
        // it is closed. Re-applying every tick would fight anything the user
        // does by hand while the lid is closed.
        let externals = isEnabled && !isEngaged ? activeExternalDisplays().count : 0
        let monitorAppeared = externals > lastExternalCount
        lastExternalCount = externals
        if isEnabled, !isEngaged, externals > 0, lidChanged || monitorAppeared {
            engage()
        }
    }

    // MARK: Engaging

    /// - Parameter returning: monitors to turn on before everything is
    ///   switched off: ones this mode had off that are plugged in again.
    private func engage(turningOnFirst returning: [CGDirectDisplayID] = []) {
        guard !isEngaged, transition == nil else { return }
        generation += 1
        let current = generation
        transition = Task { [weak self] in
            await self?.performEngage(turningOnFirst: returning)
            if self?.generation == current { self?.transition = nil }
        }
    }

    private func performEngage(turningOnFirst returning: [CGDirectDisplayID]) async {
        // No monitor (the cable is unplugged, say): there is nothing to turn
        // off, so leave the closed lid to macOS and let the Mac sleep as usual.
        let monitor = activeExternalDisplays().first
        guard monitor != nil || !returning.isEmpty else { return }

        if standIn == nil {
            do {
                try makeStandIn(
                    monitor.map(Self.specification(standingInFor:))
                        ?? lastStandInSpecification ?? Self.specification(standingInFor: nil))
            } catch {
                report(error)
                return
            }
        }

        // Wait for the window server to make the hidden screen part of the
        // desktop before turning anything off.
        var isReady = false
        for _ in 0..<30 {
            if Task.isCancelled { return }
            if let id = standIn?.displayID, Self.isActive(id) {
                isReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard isReady else {
            standIn = nil
            report(DisplayError.unsupported(
                "the hidden screen did not come up, so the external display was left on"))
            return
        }
        if Task.isCancelled { return }

        if !returning.isEmpty {
            // With the lid closed and no screen left, macOS may have put its
            // displays to sleep, and asleep it ignores a monitor coming back.
            // Wake them, as a key press would, and turn the monitors on.
            logger.notice("Bringing back \(returning, privacy: .public): waking the displays")
            Self.wakeDisplays()
            let cameOn = await turnOn(returning)
            logger.notice("\(cameOn ? "On" : "Not on after 5 s", privacy: .public)")
            // A moment with a picture before switching it off again: about a
            // second is what was seen to settle the LG into standby.
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }

        // The lid may have opened while we waited.
        guard Clamshell.isClosed() == true, isEnabled else {
            standIn = nil
            return
        }

        // macOS can tear the hidden screen down at any time, and then nothing
        // would be left to show the desktop; its callback restores everything.
        guard let id = standIn?.displayID, Self.isActive(id) else {
            logger.notice("Hidden screen gone before switching off")
            return
        }

        // Whatever is on now, a monitor just turned on included.
        let externals = activeExternalDisplays()
        guard !externals.isEmpty else {
            // Nothing to stand in for after all. A monitor still waiting to be
            // turned on gets another try on a later tick.
            logger.notice("No monitor on to switch off: removing the hidden screen")
            standIn = nil
            return
        }

        // Read IOKit while the monitors are still on: once they are off, it is
        // the only place that can still tell them from unplugged ones.
        let attached = DisplayHardware.attachedExternalMonitors()
        for display in externals {
            do {
                try DisplayArrangement.setEnabled(false, for: display.id, option: .forAppOnly)
                turnedOff.append(display)
                // Off on purpose now, so no longer waiting to be seen on.
                leftOff.forget(display.id)
            } catch {
                report(error)
            }
        }
        unplugWatch = DisplayHardware.UnplugWatch(
            turningOff: turnedOff.map(DisplayHardware.Identity.init), attached: attached)
        isEngaged = true
        logger.notice("Engaged: switched off \(self.turnedOff.map(\.id), privacy: .public)")
    }

    // MARK: Disengaging

    private func disengage() {
        generation += 1
        transition?.cancel()
        transition = nil
        restore()
    }

    /// Turn back on what this mode turned off and remove the hidden screen.
    /// Safe to call when nothing was changed; the app calls it on quit too.
    func restore() {
        restore(keepingStandIn: false)
    }

    /// - Parameter keepingStandIn: leave the hidden screen up, so the
    ///   displays stay awake while the monitors are brought back.
    private func restore(keepingStandIn: Bool) {
        for display in turnedOff {
            // Kept until CoreGraphics lists it again, normally by the next
            // tick. The reason is a monitor unplugged in the meantime: macOS
            // ignores turning it on, so a failure here is expected, yet it
            // keeps the monitor off, and plugged back in it would stay dark
            // for as long as this app runs. `bringBackReturnedMonitors` retries.
            leftOff.add(display.id, identity: DisplayHardware.Identity(display))
            try? DisplayArrangement.setEnabled(true, for: display.id, option: .forAppOnly)
        }
        turnedOff.removeAll()
        unplugWatch = nil
        isEngaged = false

        // Remove the hidden screen only after the monitor is back, so the
        // desktop always has somewhere to be.
        if !keepingStandIn { standIn = nil }
    }

    /// Bring back the monitors `restore()` could not turn on, once IOKit sees
    /// them plugged in again. Nothing is read while there are none.
    private func bringBackReturnedMonitors(lidClosed: Bool) {
        // An engage under way is already bringing them back.
        guard !leftOff.isEmpty, transition == nil else { return }
        let due = leftOff.displaysToTurnOn(
            online: DisplayRegistry.onlineDisplayIDs(),
            attached: DisplayHardware.attachedExternalMonitors())
        guard !due.isEmpty else { return }
        logger.notice("Monitor \(due, privacy: .public) back, lid \(lidClosed ? "closed" : "open", privacy: .public)")

        // With the lid closed this mode wants them off, but leaving them off
        // is not enough: back from a power cut with no picture, a monitor
        // keeps lighting up looking for one. So they are turned on and then
        // switched off cleanly, the way closing the lid does it.
        if lidClosed, isEnabled, !isEngaged {
            engage(turningOnFirst: due)
            return
        }
        for id in due {
            do {
                try DisplayArrangement.setEnabled(true, for: id, option: .forAppOnly)
            } catch {
                // A try can land just as the monitor drops off for a moment
                // (it fails with 1001), and the next tick tries again. Only
                // the last try of a plug-in is worth a word.
                if !leftOff.hasTriesLeft(for: id) { report(error) }
            }
        }
    }

    // MARK: Helpers

    /// Create the hidden screen.
    private func makeStandIn(_ specification: VirtualDisplay.Specification) throws {
        let token = UUID()
        standIn = try VirtualDisplay(specification) { [weak self] in
            // macOS tore the screen down on its own. With the monitor off that
            // would leave no display at all, so undo everything rather than
            // keep half the arrangement. A teardown this mode caused itself
            // finds the token gone and is ignored.
            Task { @MainActor in
                guard let self, self.standInToken == token else { return }
                self.restore()
            }
        }
        standInToken = token
        lastStandInSpecification = specification
    }

    /// Turn on monitors that are plugged in but off, and wait for them to
    /// join the desktop: up to five seconds, asking again every second, as
    /// the first asks can come before the displays have woken. Returns
    /// whether they all did.
    private func turnOn(_ ids: [CGDirectDisplayID]) async -> Bool {
        for _ in 0..<5 {
            for id in ids where !Self.isActive(id) {
                // A failure only means "not yet"; it is asked again.
                try? DisplayArrangement.setEnabled(true, for: id, option: .forAppOnly)
            }
            for _ in 0..<10 {
                if ids.allSatisfy(Self.isActive) { return true }
                if Task.isCancelled { return false }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return false
    }

    /// Whether a display is part of the desktop right now. Not
    /// `CGDisplayIsActive(id) != 0`: for a display CoreGraphics does not
    /// know, as it did not know the LG after the Mac slept through a power
    /// cut, that returns -1, which reads as on.
    private static func isActive(_ id: CGDirectDisplayID) -> Bool {
        DisplayRegistry.activeDisplayIDs().contains(id)
    }

    /// Wake the displays, as a key press would. With the lid closed that
    /// lights nothing by itself: the built-in screen stays off, and a monitor
    /// shows only what it is then given.
    private static func wakeDisplays() {
        var assertion = IOPMAssertionID(0)
        let result = IOPMAssertionDeclareUserActivity(
            "AwesomeDisplay lid-closed mode" as CFString, kIOPMUserActiveLocal, &assertion)
        guard result == kIOReturnSuccess else { return }
        // Only the wake is wanted. Held, the assertion would keep the displays
        // awake for as long as the energy settings allow.
        let held = assertion
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            IOPMAssertionRelease(held)
        }
    }

    /// Physical external monitors that are currently drawing a desktop.
    private func activeExternalDisplays() -> [DisplayInfo] {
        DisplayRegistry.displays().filter { !$0.isBuiltin && !$0.isVirtual && $0.isActive }
    }

    /// A hidden screen the same size as the monitor it replaces, so windows
    /// keep their places and a remote session looks like the desk does.
    private static func specification(
        standingInFor display: DisplayInfo?
    ) -> VirtualDisplay.Specification {
        let size = display?.bounds.size ?? CGSize(width: 1920, height: 1080)
        return VirtualDisplay.Specification(
            name: "Lid-closed screen",
            resolutions: [
                .init(width: max(Int(size.width), 640), height: max(Int(size.height), 480))
            ],
            refreshRates: [60],
            hiDPI: false,
            diagonalInches: display?.diagonalInches ?? 27,
            productID: 0x00FE,
            // Fixed, so macOS recognises it as the same screen every time and
            // keeps its arrangement and settings.
            serialNumber: 0x4C49_4400)
    }

    private func report(_ error: Error) {
        reportProblem?(error)
    }
}

/// The switch in the "Every display" section.
struct LidHeadlessRow: View {
    @ObservedObject var mode: LidHeadlessMode

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledField("Lid closed") {
                Toggle(
                    "",
                    isOn: Binding(get: { mode.isEnabled }, set: { mode.setEnabled($0) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .help(
                "When the lid closes, turn external displays off and keep a hidden "
                    + "screen for remote access (Jump Desktop, Screen Sharing, automation).")

            Text(caption)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var caption: String {
        if mode.isEngaged {
            return "Active: external displays are off. Remote sessions use a hidden screen."
        }
        if mode.isEnabled {
            return "Closing the lid turns external displays off but keeps a hidden screen for remote access."
        }
        return "Off: closing the lid leaves external displays to macOS."
    }
}
