import AppKit
import AwesomeDisplayCore
import SwiftUI

/// Menu-bar entry point.
///
/// Built on `NSStatusItem` rather than SwiftUI's `MenuBarExtra` so the app
/// runs correctly whether or not it is inside a bundle. That matters during
/// development: `swift run AwesomeDisplayApp` produces a bare executable, and
/// `MenuBarExtra` needs the app bundle's Info.plist to behave.
///
/// `setActivationPolicy(.accessory)` does what `LSUIElement` does in a plist --
/// no Dock icon, no menu bar of its own -- and works without one.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = DisplayStore()
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "sun.max", accessibilityDescription: "awesome-display")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        popover.behavior = .transient
        popover.animates = false

        let content = NSHostingController(rootView: PopoverView(store: store))
        // Without this the popover keeps whatever size it had at first layout,
        // so expanding a display's controls would scroll inside a fixed box
        // instead of making the panel taller. The SwiftUI side still caps the
        // height, so a Mac with six displays gets a scroll view rather than a
        // popover running off the screen.
        content.sizingOptions = [.preferredContentSize]
        popover.contentViewController = content

        registerAutomationHooks()
    }

    /// Distributed notifications that open and close the panel.
    ///
    /// An accessory app has no window to activate and no Dock icon to click,
    /// so without this there is no way to reach it except the mouse. These
    /// hooks let a script, a hotkey tool or the `awesomedisplay` CLI bring the
    /// panel up:
    ///
    /// ```
    /// notifyutil -p pro.awesomedisplay.showPanel
    /// ```
    private func registerAutomationHooks() {
        let center = DistributedNotificationCenter.default()
        // `.deliverImmediately` matters here. An accessory app is never the
        // active application, and the default suspension behaviour queues
        // notifications for inactive apps -- so without this the panel would
        // only appear once something else brought the app forward, which for
        // a menu-bar app is never.
        center.addObserver(
            self, selector: #selector(showPanelNotification),
            name: Notification.Name("pro.awesomedisplay.showPanel"), object: nil,
            suspensionBehavior: .deliverImmediately)
        center.addObserver(
            self, selector: #selector(hidePanelNotification),
            name: Notification.Name("pro.awesomedisplay.hidePanel"), object: nil,
            suspensionBehavior: .deliverImmediately)
        center.addObserver(
            self, selector: #selector(showDiagnosticsNotification),
            name: Notification.Name("pro.awesomedisplay.showDiagnostics"), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func showPanelNotification() { open() }
    @objc private func hidePanelNotification() { close() }
    @objc private func showDiagnosticsNotification() { DiagnosticsWindow.show() }

    @objc private func togglePopover() {
        popover.isShown ? close() : open()
    }

    private func open() {
        guard !popover.isShown, let button = statusItem.button else { return }

        // Re-read on open: the brightness keys, System Settings and another
        // display utility can all have moved things since last time.
        store.reload()
        store.startPolling()

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func close() {
        popover.performClose(nil)
        store.stopPolling()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Gamma tables and virtual displays belong to this process. macOS
        // cleans both up on exit, but doing it here means the screen is back
        // to normal before the app disappears rather than a moment after.
        try? GammaController.resetAll()
        // Turning the monitor off was app-only, so macOS would undo it anyway;
        // doing it here brings the monitor back before the hidden screen goes.
        store.lidMode.restore()
    }

    /// Quitting from the Dock menu or a Cmd-Q while another app is focused
    /// should still work, so never refuse termination.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

let application = NSApplication.shared
// Top-level code is not main-actor isolated, but by the time it runs we are on
// the main thread by definition, so asserting that is accurate rather than a
// workaround.
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.run()
