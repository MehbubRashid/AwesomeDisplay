import AppKit
import AwesomeDisplayCore
import SwiftUI

/// The `doctor` report, in a window.
///
/// Worth a real window rather than a popover section: when a feature stops
/// working after a macOS update, this is the page that says which symbol
/// disappeared and what it took with it.
enum DiagnosticsWindow {
    private static var window: NSWindow?

    @MainActor
    static func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let controller = NSHostingController(rootView: DiagnosticsView())
        let window = NSWindow(contentViewController: controller)
        window.title = "Diagnostics"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 520, height: 540))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

struct DiagnosticsView: View {
    private let report = Doctor.run()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary

                ForEach(report.groups, id: \.name) { group in
                    group_(group)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                report.isHealthy
                    ? "Everything this app needs is present."
                    : "\(report.missing.count) private symbols are missing on this macOS build."
            )
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(report.isHealthy ? Theme.hardware : Theme.software)

            Text(
                "\(report.availableProbes) of \(report.totalProbes) symbols found. "
                    + "\(report.osVersion), \(report.architecture)."
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            if !report.isHealthy {
                Text(
                    "Each line below names the feature its symbol supports, so you can tell what stopped working."
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func group_(_ group: Doctor.Group) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(group.name).font(.system(size: 12, weight: .semibold))
                Text(
                    group.isComplete
                        ? "all \(group.probes.count)"
                        : "\(group.available) of \(group.probes.count)"
                )
                .font(.system(size: 10))
                .steadyNumber()
                .foregroundStyle(group.isComplete ? Theme.hardware : Theme.software)
            }

            ForEach(group.probes, id: \.name) { probe in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: probe.isAvailable ? "checkmark" : "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(probe.isAvailable ? Theme.hardware : Theme.software)
                        .frame(width: 10)
                    Text(probe.name)
                        .font(.system(size: 11, design: .monospaced))
                    Spacer(minLength: 8)
                    Text(probe.usedFor)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
