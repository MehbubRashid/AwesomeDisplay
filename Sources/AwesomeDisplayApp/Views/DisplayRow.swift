import AwesomeDisplayCore
import SwiftUI

/// One display's controls.
///
/// Brightness is always visible because it is what people open this for;
/// resolution, rotation and HiDPI sit behind a chevron so two monitors still
/// fit in a popover rather than a window.
struct DisplayRow: View {
    let entry: DisplayEntry
    @ObservedObject var store: DisplayStore

    @State private var isExpanded: Bool

    init(entry: DisplayEntry, store: DisplayStore) {
        self.entry = entry
        self.store = store
        _isExpanded = State(initialValue: ExpansionMemory.isExpanded(entry))
    }

    private var mechanismColor: Color { Theme.color(for: entry.mechanism) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowSpacing) {
            header
            brightness
            if isExpanded { details }
        }
        .padding(.horizontal, Theme.horizontalPadding)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.info.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            if entry.info.isMain {
                Text("main")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if entry.info.isVirtual {
                Text("virtual")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Text(resolutionText)
                .font(.system(size: 11))
                .steadyNumber()
                .foregroundStyle(.secondary)

            if let definitionID = entry.virtualDefinitionID {
                Toggle(
                    "",
                    isOn: Binding(
                        // Read the saved flag rather than assuming a row that
                        // exists means on. They agree today; asserting it here
                        // would make them silently disagree if that changes.
                        get: {
                            store.virtualDefinitions
                                .first { $0.id == definitionID }?.isEnabled ?? true
                        },
                        set: { store.setVirtualDisplayEnabled($0, for: definitionID) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Disconnect this virtual display")
            }

            Button {
                withAnimation(.easeOut(duration: 0.14)) { isExpanded.toggle() }
                ExpansionMemory.setExpanded(isExpanded, for: entry)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide resolution and rotation" : "Show resolution and rotation")
        }
    }

    private var resolutionText: String {
        let points = "\(Int(entry.info.bounds.width))×\(Int(entry.info.bounds.height))"
        return entry.info.backingScaleFactor > 1.5 ? "\(points) @2x" : points
    }

    // MARK: Brightness

    @ViewBuilder
    private var brightness: some View {
        if entry.brightness != nil, entry.mechanism != nil {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 13)

                    Slider(value: store.brightnessBinding(for: entry.id), in: 0...1)
                        .controlSize(.small)
                        // The whole design idea: the fill says whether this is
                        // the real backlight or a scaled gamma table.
                        .tint(mechanismColor)

                    Text(percentText)
                        .font(.system(size: 11))
                        .steadyNumber()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }

                Text(
                    entry.brightnessIsUnknown
                        ? Theme.label(for: entry.mechanism) + " — move to set"
                        : Theme.label(for: entry.mechanism)
                )
                .font(.system(size: 10))
                .foregroundStyle(mechanismColor)
                .padding(.leading, 23)
            }
        } else if store.isLoadingMechanisms {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking how this display can be controlled")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(Theme.label(for: nil))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var percentText: String {
        guard let brightness = entry.brightness else { return "—" }
        if entry.brightnessIsUnknown { return "?" }
        return "\(Int((brightness * 100).rounded()))%"
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().opacity(0.5)

            if !entry.selectableModes.isEmpty {
                LabeledField("Resolution") {
                    Picker("", selection: modeSelection) {
                        ForEach(entry.selectableModes) { mode in
                            Text(modeLabel(mode)).tag(mode.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }

            LabeledField("Rotation") {
                Picker("", selection: rotationSelection) {
                    ForEach([0, 90, 180, 270], id: \.self) { degrees in
                        Text("\(degrees)°").tag(degrees)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
            }

            if entry.isHiDPICandidate || entry.isHiDPIActive {
                hiDPIControl
            }

        }
    }

    private var hiDPIControl: some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledField("HiDPI") {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { entry.isHiDPIActive },
                        set: { store.setHiDPI($0, for: entry.id) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            Text(hiDPIExplanation)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hiDPIExplanation: String {
        if entry.isHiDPIActive {
            return "Rendering at 2x on a virtual screen mirrored onto this one."
        }
        let width = Int(entry.info.pixelSize.width) / 2
        let height = Int(entry.info.pixelSize.height) / 2
        return "Gives you a \(width)×\(height) desktop at full pixel density."
    }

    // MARK: Bindings

    private var modeSelection: Binding<Int> {
        Binding(
            get: { entry.currentModeIndex ?? entry.selectableModes.first?.id ?? 0 },
            set: { store.apply(modeIndex: $0, to: entry.id) })
    }

    private var rotationSelection: Binding<Int> {
        Binding(
            get: { Int(entry.info.rotation) },
            set: { store.setRotation($0, for: entry.id) })
    }

    private func modeLabel(_ mode: DisplayMode) -> String {
        var text = "\(mode.width)×\(mode.height)"
        if mode.isHiDPI { text += " @2x" }
        if mode.refreshRate > 0 { text += "  \(mode.refreshRate) Hz" }
        if !mode.isPublic { text += "  (hidden)" }
        return text
    }
}

/// Remembers which displays were left expanded.
///
/// Someone who always wants to see the resolution picker for their external
/// monitor should not have to open it every time, and someone who only ever
/// touches brightness should not have to close it. Keyed by display UUID
/// rather than ID, so it survives the IDs being reassigned on reconnect.
enum ExpansionMemory {
    private static let prefix = "expandedDisplay."

    private static func key(for entry: DisplayEntry) -> String {
        prefix + (entry.info.uuid?.uuidString ?? "id-\(entry.id)")
    }

    static func isExpanded(_ entry: DisplayEntry) -> Bool {
        UserDefaults.standard.bool(forKey: key(for: entry))
    }

    static func setExpanded(_ expanded: Bool, for entry: DisplayEntry) {
        UserDefaults.standard.set(expanded, forKey: key(for: entry))
    }
}

/// A label on the left, a control on the right, aligned across every row.
struct LabeledField<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
    }
}
