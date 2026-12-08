import AwesomeDisplayCore
import CoreGraphics
import Foundation

/// `awesomedisplay display` -- geometry, power and arrangement.
struct DisplayCommand: Command {
    static let name = "display"
    static let summary = "Rotation, underscan, HDR, mirroring and arrangement"
    static let usage = """
        awesomedisplay display rotate <0|90|180|270> [--display <sel>]
        awesomedisplay display underscan <0-100> [--display <sel>]
        awesomedisplay display hdr <on|off> [--display <sel>]
        awesomedisplay display presets [--display <sel>]
        awesomedisplay display preset <N> [--display <sel>]
            Reference presets, on displays that have them (XDR panels).

        awesomedisplay display on|off [--display <sel>]
            Remove a display from the desktop without unplugging it.
            Reverts at logout, so a display that does not come back is
            recoverable. A display that is off is no longer listed: `off`
            prints the ID that `on --display <id>` takes to bring it back.

        awesomedisplay display mirror <source-sel> [--display <sel>]
        awesomedisplay display unmirror [--display <sel>]

        awesomedisplay display save <name>
        awesomedisplay display restore <name>
        awesomedisplay display arrangements
            Capture and reapply where the displays sit. Matching is by display
            UUID, so it survives the IDs being reassigned on reconnect.

        awesomedisplay display detect
            Ask the window server to rescan the bus.
        """

    func run(_ arguments: Arguments) throws {
        let subcommand = arguments.positional.first ?? "arrangements"
        switch subcommand {
        case "rotate": try rotate(arguments)
        case "underscan": try underscan(arguments)
        case "hdr": try hdr(arguments)
        case "presets": try listPresets(arguments)
        case "preset": try setPreset(arguments)
        case "on": try setEnabled(true, arguments)
        case "off": try setEnabled(false, arguments)
        case "mirror": try mirror(arguments)
        case "unmirror": try unmirror(arguments)
        case "save": try save(arguments)
        case "restore": try restore(arguments)
        case "arrangements": try arrangements(arguments)
        case "detect":
            SkyLight.detectDisplays()
            Output.success("asked the window server to rescan")
        default: throw CLIError.unknownCommand("display \(subcommand)")
        }
    }

    // MARK: Geometry

    private func rotate(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let raw = try arguments.require(at: 1, named: "0|90|180|270")
        guard let degrees = Int(raw) else {
            throw CLIError.badValue(option: "rotation", value: raw, expected: "0, 90, 180 or 270")
        }
        try SkyLight.setRotation(degrees, for: display.id)
        Output.success("\(display.name) rotated to \(degrees)°")
    }

    private func underscan(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let raw = try arguments.require(at: 1, named: "0-100")
        guard let percent = Double(raw.hasSuffix("%") ? String(raw.dropLast()) : raw),
            (0...100).contains(percent)
        else {
            throw CLIError.badValue(option: "underscan", value: raw, expected: "0 to 100")
        }
        try SkyLight.setUnderscan(percent / 100, for: display.id)
        Output.success(String(format: "%@ underscan set to %.0f%%", display.name, percent))
    }

    private func hdr(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let raw = try arguments.require(at: 1, named: "on|off")
        let enabled = ["on", "true", "yes", "1"].contains(raw.lowercased())
        try SkyLight.setHDREnabled(enabled, for: display.id)
        Output.success("\(display.name) HDR \(enabled ? "on" : "off")")
    }

    // MARK: Presets

    private func listPresets(_ arguments: Arguments) throws {
        let showAll = arguments.flag("all-presets")

        for display in try targetDisplays(arguments) {
            let presets = SkyLight.presets(display: display.id)
            guard !presets.isEmpty else {
                print("\(display.name): no reference presets")
                continue
            }

            let shown = showAll ? presets : presets.filter { $0.isVisible || $0.isActive }
            Output.heading(
                "\(display.name) -- \(shown.count) reference presets"
                    + (showAll ? "" : " (\(presets.count) including internal ones)"))

            var rows: [[String]] = [["#", "PRESET", "SDR", "HDR", ""]]
            for preset in shown {
                rows.append([
                    "\(preset.index)",
                    preset.isActive ? Output.styled(preset.name, .cyan) : preset.name,
                    preset.maximumSDRLuminance.map { "\($0) nits" } ?? "—",
                    preset.maximumHDRLuminance.map { "\($0) nits" } ?? "—",
                    preset.isActive ? Output.styled("active", .green) : "",
                ])
            }
            Output.table(rows)

            if !showAll, presets.count > shown.count {
                print("")
                print(
                    Output.styled(
                        "\(presets.count - shown.count) internal presets hidden; "
                            + "--all-presets shows them.", .dim))
            }
        }
    }

    private func setPreset(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let raw = try arguments.require(at: 1, named: "INDEX")
        guard let index = Int(raw) else {
            throw CLIError.badValue(option: "preset", value: raw, expected: "a preset index")
        }
        try SkyLight.setActivePresetIndex(index, for: display.id)
        Output.success("\(display.name) switched to preset \(index)")
    }

    // MARK: Power and mirroring

    private func setEnabled(_ enabled: Bool, _ arguments: Arguments) throws {
        // A display that is off has left every list a selector is matched
        // against -- to CoreGraphics it looks unplugged -- so `on` also takes
        // the ID that `off` printed.
        if enabled, let id = turnedOffDisplay(arguments) {
            try DisplayArrangement.setEnabled(true, for: id)
            Output.success("\(CoreDisplayInfo.productName(for: id) ?? "display \(id)") turned on")
            return
        }

        let display = try targetDisplay(arguments)
        if !enabled, display.isMain, DisplayRegistry.displays().count == 1 {
            throw DisplayError.invalidArgument(
                "refusing to disable the only display -- there would be nothing left to undo it on")
        }
        try DisplayArrangement.setEnabled(enabled, for: display.id)
        Output.success("\(display.name) turned \(enabled ? "on" : "off")")
        if !enabled {
            // From here on the display is not listed anywhere, so this is the
            // moment to say how to bring it back.
            print(
                Output.styled(
                    "Turn it back on with: awesomedisplay display on --display \(display.id)",
                    .dim))
        }
    }

    /// `--display` given as the raw ID of a display that is off: one
    /// CoreGraphics still knows, but no longer lists as online.
    private func turnedOffDisplay(_ arguments: Arguments) -> CGDirectDisplayID? {
        guard let selector = arguments.string("display", "d"),
            let id = CGDirectDisplayID(selector),
            !DisplayRegistry.onlineDisplayIDs().contains(id),
            CGDisplayVendorNumber(id) != 0
        else { return nil }
        return id
    }

    private func mirror(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let sourceSelector = try arguments.require(at: 1, named: "SOURCE")
        let source = try DisplayRegistry.resolve(sourceSelector)
        guard source.id != display.id else {
            throw DisplayError.invalidArgument("a display cannot mirror itself")
        }
        try DisplayArrangement.setMirror(of: source.id, for: display.id)
        Output.success("\(display.name) now mirrors \(source.name)")
    }

    private func unmirror(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        try DisplayArrangement.setMirror(of: nil, for: display.id)
        Output.success("\(display.name) no longer mirrors anything")
    }

    // MARK: Arrangement

    private func save(_ arguments: Arguments) throws {
        let name = try arguments.require(at: 1, named: "NAME")
        let snapshot = DisplayArrangement.capture()
        try DisplayArrangement.save(snapshot, named: name)
        Output.success("saved arrangement \"\(name)\": \(snapshot.description)")
    }

    private func restore(_ arguments: Arguments) throws {
        let name = try arguments.require(at: 1, named: "NAME")
        let saved = try DisplayArrangement.load()
        guard let snapshot = saved[name] else {
            throw DisplayError.invalidArgument(
                saved.isEmpty
                    ? "no arrangements saved yet -- use `display save <name>`"
                    : "no arrangement named \"\(name)\"; have: "
                        + saved.keys.sorted().joined(separator: ", "))
        }
        let moved = try DisplayArrangement.restore(snapshot)
        Output.success("restored \"\(name)\" -- moved \(moved) display(s)")
    }

    private func arrangements(_ arguments: Arguments) throws {
        let saved = try DisplayArrangement.load()
        Output.heading("Current arrangement")
        print("  " + DisplayArrangement.capture().description)

        guard !saved.isEmpty else {
            print("")
            print(Output.styled("No saved arrangements. `display save <name>` adds one.", .dim))
            return
        }

        print("")
        Output.heading("Saved")
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        for name in saved.keys.sorted() {
            guard let snapshot = saved[name] else { continue }
            print("  \(Output.styled(name, .cyan))  \(formatter.string(from: snapshot.capturedAt))")
            print("    \(snapshot.description)")
        }
    }
}
