import AppKit
import AwesomeDisplayCore
import CoreGraphics
import SwiftUI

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
///   turned on as soon as it is back.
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
    private var standIn: VirtualDisplay?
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
        // Whatever the lid is doing: a monitor this mode left dark has to be
        // turned on once it is back, open lid or closed.
        turnOnReturnedMonitors()

        guard let closed = Clamshell.isClosed() else { return }
        let lidChanged = closed != lastLidClosed
        lastLidClosed = closed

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
        if isEngaged,
            unplugWatch?.allUnplugged(attached: DisplayHardware.attachedExternalMonitors()) == true
        {
            restore()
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

    private func engage() {
        guard !isEngaged, transition == nil else { return }
        generation += 1
        let current = generation
        transition = Task { [weak self] in
            await self?.performEngage(generation: current)
            if self?.generation == current { self?.transition = nil }
        }
    }

    private func performEngage(generation current: Int) async {
        let externals = activeExternalDisplays()
        // No monitor (the cable is unplugged, say): there is nothing to turn
        // off, so leave the closed lid to macOS and let the Mac sleep as usual.
        guard !externals.isEmpty else { return }

        if standIn == nil {
            do {
                standIn = try VirtualDisplay(Self.specification(standingInFor: externals.first)) {
                    [weak self] in
                    // macOS tore the screen down on its own. With the monitor
                    // off that would leave no display at all, so undo
                    // everything rather than keep half the arrangement. A
                    // teardown we caused ourselves arrives with an old
                    // generation and is ignored.
                    Task { @MainActor in
                        guard let self, self.generation == current else { return }
                        self.restore()
                    }
                }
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
            if let id = standIn?.displayID, CGDisplayIsActive(id) != 0 {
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

        // The lid may have opened while we waited.
        guard Clamshell.isClosed() == true, isEnabled else {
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
        for display in turnedOff {
            // Kept until CoreGraphics lists it again, normally by the next
            // tick. The reason is a monitor unplugged in the meantime: macOS
            // ignores turning it on, so a failure here is expected, yet it
            // keeps the monitor off, and plugged back in it would stay dark
            // for as long as this app runs. `turnOnReturnedMonitors` retries.
            leftOff.add(display.id, identity: DisplayHardware.Identity(display))
            try? DisplayArrangement.setEnabled(true, for: display.id, option: .forAppOnly)
        }
        turnedOff.removeAll()
        unplugWatch = nil

        // Remove the hidden screen only after the monitor is back, so the
        // desktop always has somewhere to be.
        standIn = nil
        isEngaged = false
    }

    /// Turn on the monitors `restore()` could not, once IOKit sees them
    /// plugged in again. Nothing is read while there are none.
    private func turnOnReturnedMonitors() {
        guard !leftOff.isEmpty else { return }
        let due = leftOff.displaysToTurnOn(
            online: DisplayRegistry.onlineDisplayIDs(),
            attached: DisplayHardware.attachedExternalMonitors())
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
