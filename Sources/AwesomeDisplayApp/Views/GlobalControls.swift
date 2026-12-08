import AwesomeDisplayCore
import SwiftUI

/// Settings macOS applies to every display at once.
///
/// Kept separate from the per-display rows precisely because they are not
/// per-display: Night Shift and a framebuffer colour remap cannot be aimed at
/// one monitor, and putting them inside a display's section would imply they
/// could.
struct GlobalControls: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Every display")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            if let nightShift = store.nightShift {
                nightShiftControls(nightShift)
            }

            if let isOn = store.isTrueToneOn {
                LabeledField("True Tone") {
                    Toggle(
                        "",
                        isOn: Binding(get: { isOn }, set: { store.setTrueTone(enabled: $0) })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }

            if Framebuffer.isAvailable {
                LabeledField("Colour") {
                    Picker("", selection: colorModeSelection) {
                        ForEach(Framebuffer.RemapMode.allCases, id: \.self) { mode in
                            Text(colorModeLabel(mode)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }

            LidHeadlessRow(mode: store.lidMode)
        }
        .padding(.horizontal, Theme.horizontalPadding)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func nightShiftControls(_ nightShift: ColorModes.NightShift) -> some View {
        LabeledField("Night Shift") {
            Toggle(
                "",
                isOn: Binding(
                    get: { nightShift.isEnabled },
                    set: { store.setNightShift(enabled: $0) })
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }

        if nightShift.isEnabled {
            HStack(spacing: 8) {
                Text("Warmth")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 66, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { Double(nightShift.strength) },
                        set: { store.setNightShift(strength: $0) }), in: 0...1)
                    .controlSize(.small)

                Text("\(Int((Double(nightShift.strength) * 100).rounded()))%")
                    .font(.system(size: 11))
                    .steadyNumber()
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }
        }
    }

    private var colorModeSelection: Binding<Framebuffer.RemapMode> {
        Binding(get: { store.colorMode }, set: { store.setColorMode($0) })
    }

    private func colorModeLabel(_ mode: Framebuffer.RemapMode) -> String {
        switch mode {
        case .normal: return "Normal"
        case .inverted: return "Inverted"
        case .greyscale: return "Greyscale"
        case .invertedGreyscale: return "Inverted greyscale"
        }
    }
}
