import AwesomeDisplayCore
import SwiftUI

/// The popover.
///
/// Structure is hairline dividers between display sections rather than a stack
/// of identical shadowed cards: the displays are a list of the same kind of
/// thing, and boxing each one would add a visual frame that encodes nothing.
struct PopoverView: View {
    @ObservedObject var store: DisplayStore

    @State private var isAddingVirtualDisplay = false
    @State private var isShowingArrangements = false
    @State private var arrangementName = ""

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            Footer(
                store: store,
                isAddingVirtualDisplay: $isAddingVirtualDisplay,
                isShowingArrangements: $isShowingArrangements)
        }
        .frame(width: Theme.popoverWidth)
        .sheet(isPresented: $isAddingVirtualDisplay) {
            NewVirtualDisplaySheet(store: store, isPresented: $isAddingVirtualDisplay)
        }
        .sheet(isPresented: $isShowingArrangements) {
            ArrangementSheet(store: store, isPresented: $isShowingArrangements)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let problem = store.problem {
                    ProblemBanner(message: problem) { store.problem = nil }
                    Divider()
                }

                if store.entries.isEmpty {
                    emptyState
                } else {
                    ForEach(Array(store.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider() }
                        DisplayRow(entry: entry, store: store)
                    }
                    // Saved virtual displays that are switched off come last:
                    // they are configurations, not screens you are looking at.
                    ForEach(store.offlineVirtualDefinitions) { definition in
                        Divider()
                        OfflineVirtualRow(definition: definition, store: store)
                    }
                    Divider()
                    GlobalControls(store: store)
                }
            }
        }
        .frame(maxHeight: Theme.maximumPopoverHeight)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("No displays")
                .font(.system(size: 13, weight: .semibold))
            Text("Nothing is connected that macOS can see. Plug in a display, or add a virtual one.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add a virtual display") { isAddingVirtualDisplay = true }
                .controlSize(.small)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
    }
}

/// An inline failure notice.
///
/// Errors here are routine -- a monitor declining a DDC write is a normal
/// Tuesday -- so they explain and dismiss rather than interrupting with a
/// modal alert.
struct ProblemBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(Theme.software)
            Text(message)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, Theme.horizontalPadding)
        .padding(.vertical, 10)
        .background(Theme.software.opacity(0.08))
    }
}

/// The bar along the bottom.
struct Footer: View {
    @ObservedObject var store: DisplayStore
    @Binding var isAddingVirtualDisplay: Bool
    @Binding var isShowingArrangements: Bool

    var body: some View {
        HStack(spacing: 4) {
            FooterButton("Add display", systemImage: "plus.rectangle.on.rectangle") {
                isAddingVirtualDisplay = true
            }
            .help("Save a new virtual display")

            FooterButton("Layouts", systemImage: "rectangle.3.group") {
                isShowingArrangements = true
            }
            .help("Save and restore where the displays sit")

            FooterButton("Diagnostics", systemImage: "stethoscope") {
                DiagnosticsWindow.show()
            }
            .help("Which private APIs this macOS build still has")

            Spacer(minLength: 0)

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
            .help("Quit awesome-display. Software dimming and virtual displays end with it.")
        }
        .padding(.horizontal, Theme.horizontalPadding - 4)
        .padding(.vertical, 8)
    }
}

struct FooterButton: View {
    private let title: String
    private let systemImage: String
    private let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage).font(.system(size: 10))
                Text(title).font(.system(size: 11))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}
