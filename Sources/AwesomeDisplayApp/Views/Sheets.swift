import AwesomeDisplayCore
import SwiftUI

/// Create a virtual display.
///
/// Diagonal is a real control rather than a hidden constant because it decides
/// whether the display gets HiDPI at all: macOS works density out from pixels
/// over physical size, so the same resolution on a smaller claimed panel is
/// what earns a 2x backing store.
struct NewVirtualDisplaySheet: View {
    @ObservedObject var store: DisplayStore
    @Binding var isPresented: Bool

    /// Either one of the offered sizes, or whatever the person types.
    private enum SizeChoice: Hashable {
        case preset(width: Int, height: Int)
        case custom
    }

    @State private var name = "Virtual Display"
    @State private var sizeChoice = SizeChoice.preset(width: 1920, height: 1080)
    /// Held as text, not numbers, so a half-typed "19" is a valid state to be
    /// in rather than something the field fights you over.
    @State private var customWidth = "1920"
    @State private var customHeight = "1080"
    @State private var refreshRate = 60
    @State private var diagonal = 24.0
    @State private var wantsHiDPI = true

    @FocusState private var customFieldFocused: Bool

    private let presets: [(label: String, width: Int, height: Int)] = [
        ("1920×1080", 1920, 1080),
        ("2560×1440", 2560, 1440),
        ("3440×1440", 3440, 1440),
        ("3840×2160", 3840, 2160),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New virtual display")
                .font(.system(size: 13, weight: .semibold))

            VStack(alignment: .leading, spacing: 9) {
                LabeledField("Name") {
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 170)
                }

                LabeledField("Size") {
                    Picker("", selection: $sizeChoice) {
                        ForEach(presets, id: \.label) { preset in
                            Text(preset.label)
                                .tag(SizeChoice.preset(width: preset.width, height: preset.height))
                        }
                        Divider()
                        Text("Custom…").tag(SizeChoice.custom)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 170)
                }

                if sizeChoice == .custom {
                    LabeledField("") {
                        HStack(spacing: 6) {
                            TextField("", text: $customWidth)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(width: 62)
                                .focused($customFieldFocused)
                            Text("×")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("", text: $customHeight)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(width: 62)
                            Text("pixels")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledField("Refresh") {
                    Picker("", selection: $refreshRate) {
                        ForEach([60, 75, 120, 144], id: \.self) { rate in
                            Text("\(rate) Hz").tag(rate)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 100)
                }

                LabeledField("HiDPI") {
                    Toggle("", isOn: $wantsHiDPI)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }

                LabeledField("Panel size") {
                    HStack(spacing: 8) {
                        Slider(value: $diagonal, in: 10...48, step: 1)
                            .controlSize(.small)
                            .frame(width: 120)
                        Text(String(format: "%.0f\"", diagonal))
                            .font(.system(size: 11))
                            .steadyNumber()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(problem ?? densityNote)
                .font(.system(size: 10))
                .foregroundStyle(problem == nil ? Color.secondary : Theme.software)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Button("Add display") { create() }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(18)
        .frame(width: 330)
        .onChange(of: sizeChoice) { _, choice in
            // Seed the fields from whatever was selected, so switching to
            // Custom starts from the size you were just looking at.
            if case let .preset(width, height) = choice {
                customWidth = "\(width)"
                customHeight = "\(height)"
            } else {
                customFieldFocused = true
            }
        }
    }

    /// The chosen size, or `nil` while the custom fields do not parse.
    private var resolution: VirtualDisplay.Specification.Resolution? {
        switch sizeChoice {
        case let .preset(width, height):
            return .init(width: width, height: height)
        case .custom:
            guard let width = Int(customWidth.trimmingCharacters(in: .whitespaces)),
                let height = Int(customHeight.trimmingCharacters(in: .whitespaces)),
                width > 0, height > 0
            else { return nil }
            return .init(width: width, height: height)
        }
    }

    private var specification: VirtualDisplay.Specification? {
        guard let resolution else { return nil }
        let specification = VirtualDisplay.Specification(
            name: name.isEmpty ? "Virtual Display" : name,
            resolutions: [resolution],
            refreshRates: [refreshRate],
            hiDPI: wantsHiDPI,
            diagonalInches: diagonal,
            // The window server reserves for the maximum, so only raise the
            // cap when the chosen size actually needs it.
            allow16K: wantsHiDPI
                && max(resolution.width, resolution.height) * 2
                    > VirtualDisplay.maximumBackingSize)
        // The manager assigns a stable serial when it saves this, so the
        // display keeps its identity across disconnects.
        return specification
    }

    /// Why this cannot be created yet, in the words the person needs.
    ///
    /// Checked against the core's own rule rather than a second copy of it,
    /// so the sheet cannot drift from what creation will actually accept.
    private var problem: String? {
        guard let specification else {
            return "Enter a width and height in pixels."
        }
        do {
            _ = try VirtualDisplay.backingSize(for: specification)
            return nil
        } catch DisplayError.invalidArgument(let message) {
            // The bare message, not the error's description: "invalid
            // argument: ..." is a developer's framing, and the person reading
            // this already knows the argument is theirs.
            return message.prefix(1).uppercased() + message.dropFirst()
        } catch let error as DisplayError {
            return error.description
        } catch {
            return "\(error)"
        }
    }

    private var pixelsPerInch: Double {
        guard let resolution else { return 0 }
        let diagonalPixels =
            (Double(resolution.width * resolution.width)
                + Double(resolution.height * resolution.height)).squareRoot()
        let scale = wantsHiDPI ? 2.0 : 1.0
        return diagonalPixels * scale / diagonal
    }

    private var densityNote: String {
        guard let resolution else { return "" }
        let ppi = Int(pixelsPerInch.rounded())
        guard wantsHiDPI else {
            return "A \(resolution.width)×\(resolution.height) desktop at \(ppi) pixels per inch."
        }
        var note =
            "Backing store \(resolution.width * 2)×\(resolution.height * 2) "
            + "at \(ppi) pixels per inch."
        if max(resolution.width, resolution.height) * 2 > VirtualDisplay.maximumBackingSize {
            note += " Needs the raised \(VirtualDisplay.maximumBackingSize16K) px limit."
        }
        return note
    }

    private func create() {
        guard let specification, problem == nil else { return }
        store.addVirtualDisplay(specification)
        isPresented = false
    }
}

/// Save and restore where the displays sit.
struct ArrangementSheet: View {
    @ObservedObject var store: DisplayStore
    @Binding var isPresented: Bool

    @State private var name = ""
    @State private var saved: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Display layouts")
                .font(.system(size: 13, weight: .semibold))

            Text(DisplayArrangement.capture().description)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                TextField("Name this layout", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Button("Save") {
                    store.saveArrangement(named: name)
                    name = ""
                    saved = store.savedArrangements()
                }
                .controlSize(.small)
                .disabled(name.isEmpty)
            }

            if saved.isEmpty {
                Text("Nothing saved yet. Arrange your displays how you like them, then save the layout so you can put it back after a dock reconnects.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(saved, id: \.self) { layout in
                        HStack {
                            Text(layout).font(.system(size: 11))
                            Spacer()
                            Button("Restore") {
                                store.restoreArrangement(named: layout)
                                isPresented = false
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done") { isPresented = false }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 330)
        .onAppear { saved = store.savedArrangements() }
    }
}
