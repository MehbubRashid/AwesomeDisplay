import AwesomeDisplayCore
import SwiftUI

/// A saved virtual display that is switched off.
///
/// It has no `CGDirectDisplayID`, no brightness and no modes, so it cannot be
/// a `DisplayRow` -- there is no display. What it keeps is the only control
/// that still means anything: the switch that brings it back.
struct OfflineVirtualRow: View {
    let definition: VirtualDisplayDefinition
    @ObservedObject var store: DisplayStore

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(definition.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("off")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(failedToConnect ? Theme.software : .secondary)
            }

            Spacer(minLength: 4)

            Button {
                store.removeVirtualDisplay(definitionID: definition.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Forget \(definition.name)")

            Toggle(
                "",
                isOn: Binding(
                    get: { definition.isEnabled },
                    set: { store.setVirtualDisplayEnabled($0, for: definition.id) })
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("Connect \(definition.name)")
        }
        .padding(.horizontal, Theme.horizontalPadding)
        .padding(.vertical, 12)
    }

    /// Enabled but not connected is a failure, not a resting state: the
    /// switch says on and there is no display.
    private var failedToConnect: Bool { definition.isEnabled }

    private var detail: String {
        failedToConnect
            ? definition.summary + " — could not connect"
            : definition.summary
    }
}
