import AwesomeDisplayCore
import Foundation

/// `awesomedisplay color` -- gamma dimming, Night Shift, True Tone, inversion.
struct ColorCommand: Command {
    static let name = "color"
    static let summary = "Software dimming, colour tint, Night Shift and True Tone"
    static let usage = """
        awesomedisplay color [--display <sel>]
            Show the current colour state.

        awesomedisplay color dim <0-100> [--display <sel>] [--all] [--seconds <N>]
            Scale the gamma table. Works on any display, including ones with no
            DDC, and can go below a panel's own minimum. Costs colour depth.

            macOS restores the calibrated ramp as soon as the process that set
            it exits, so this holds the terminal until Ctrl-C (or --seconds).

        awesomedisplay color tint --red <0-100> --green <0-100> --blue <0-100>
            Per-channel gamma scaling, for warming or cooling a panel. Holds
            the terminal for the same reason.

        awesomedisplay color reset [--all]
            Restore the ColorSync-calibrated table.

        awesomedisplay color nightshift <on|off|0-100>
            Night Shift. A number sets the warmth as well as switching it on.

        awesomedisplay color truetone <on|off>

        awesomedisplay color mode <normal|inverted|greyscale|inverted-greyscale>
            Framebuffer-level colour remap. Applies to every display, and
            unlike a gamma tint it also affects screen captures.
        """

    func run(_ arguments: Arguments) throws {
        switch arguments.positional.first ?? "status" {
        case "status": try status(arguments)
        case "dim": try dim(arguments)
        case "tint": try tint(arguments)
        case "reset": try reset(arguments)
        case "nightshift", "night-shift": try nightShift(arguments)
        case "truetone", "true-tone": try trueTone(arguments)
        case "mode", "remap": try remap(arguments)
        default: throw CLIError.unknownCommand("color \(arguments.positional[0])")
        }
    }

    // MARK: status

    private func status(_ arguments: Arguments) throws {
        Output.heading("Colour state")
        Output.detail(
            "console session",
            GammaController.ownsConsole
                ? Output.styled("owned -- gamma changes allowed", .green)
                : Output.styled("not owned -- gamma changes will be refused", .yellow))

        if let nightShift = ColorModes.nightShift() {
            Output.detail(
                "Night Shift",
                String(
                    format: "%@, strength %.0f%%%@", nightShift.isEnabled ? "on" : "off",
                    nightShift.strength * 100, nightShift.isActive ? " (active now)" : ""))
        } else {
            Output.detail("Night Shift", "not supported")
        }

        if let trueTone = ColorModes.isTrueToneEnabled() {
            Output.detail("True Tone", trueTone ? "on" : "off")
        } else {
            Output.detail("True Tone", "not supported")
        }

        Output.detail(
            "colour remap",
            Framebuffer.isAvailable ? "available" : "not available on this Mac")

        print("")
        var rows: [[String]] = [["DISPLAY", "GAMMA TABLE", "SOFTWARE DIM"]]
        for display in DisplayRegistry.displays() {
            let table = try? GammaController.table(for: display.id)
            let entries = table.map { "\($0.count) entries" } ?? "unreadable"
            // The top of the ramp tells us whether anything is scaling it down.
            let peak = table.map { Double($0.red.last ?? 1) } ?? 1
            rows.append([
                display.name, entries,
                peak > 0.999 ? "none" : String(format: "%.0f%%", peak * 100),
            ])
        }
        Output.table(rows)
    }

    // MARK: dim / tint / reset

    private func dim(_ arguments: Arguments) throws {
        let raw = try arguments.require(at: 1, named: "0-100")
        let level = try fraction(raw, named: "level")
        let displays = try targetDisplays(arguments)

        for display in displays {
            try GammaController.apply(
                GammaController.Adjustment(brightness: level), to: display.id)
            Output.success(String(format: "%@ dimmed to %.0f%%", display.name, level * 100))
        }
        try holdGamma(arguments, displays: displays)
    }

    private func tint(_ arguments: Arguments) throws {
        let red = try arguments.double("red", "r").map { $0 / 100 } ?? 1
        let green = try arguments.double("green", "g").map { $0 / 100 } ?? 1
        let blue = try arguments.double("blue", "b").map { $0 / 100 } ?? 1
        let brightness = try arguments.double("brightness").map { $0 / 100 } ?? 1

        let adjustment = GammaController.Adjustment(
            brightness: brightness, red: red, green: green, blue: blue)
        let displays = try targetDisplays(arguments)

        for display in displays {
            try GammaController.apply(adjustment, to: display.id)
            Output.success(
                String(
                    format: "%@ tinted R %.0f%% G %.0f%% B %.0f%% at %.0f%% brightness",
                    display.name, red * 100, green * 100, blue * 100, brightness * 100))
        }
        try holdGamma(arguments, displays: displays)
    }

    /// Keep the gamma table applied.
    ///
    /// CoreGraphics restores the calibrated ramp the moment the process that
    /// set it exits, so a command that returns straight away leaves the screen
    /// exactly as it found it. Holding is the only way a CLI can offer this;
    /// a resident app (the menu-bar build) does not need to.
    private func holdGamma(_ arguments: Arguments, displays: [DisplayInfo]) throws {
        let names = displays.map(\.name).joined(separator: ", ")
        Hold.untilInterrupted(
            seconds: try arguments.double("seconds"),
            message: "macOS drops gamma changes when this process exits, so it is held open."
        ) {
            Output.success("restored \(names)")
        }
    }

    private func reset(_ arguments: Arguments) throws {
        // Restoring ColorSync settings is global, so --all and a single
        // display do the same thing; say so rather than implying otherwise.
        try GammaController.resetAll()
        Output.success("restored the calibrated gamma tables on every display")
    }

    // MARK: Night Shift / True Tone

    private func nightShift(_ arguments: Arguments) throws {
        let value = try arguments.require(at: 1, named: "on|off|0-100")
        switch value.lowercased() {
        case "on", "true", "yes":
            try ColorModes.setNightShift(enabled: true)
            Output.success("Night Shift on")
        case "off", "false", "no":
            try ColorModes.setNightShift(enabled: false)
            Output.success("Night Shift off")
        default:
            let strength = try fraction(value, named: "strength")
            try ColorModes.setNightShift(strength: Float(strength))
            try ColorModes.setNightShift(enabled: true)
            Output.success(String(format: "Night Shift on at %.0f%%", strength * 100))
        }
    }

    private func trueTone(_ arguments: Arguments) throws {
        let value = try arguments.require(at: 1, named: "on|off")
        let enabled = ["on", "true", "yes", "1"].contains(value.lowercased())
        try ColorModes.setTrueTone(enabled: enabled)
        Output.success("True Tone \(enabled ? "on" : "off")")
    }

    private func remap(_ arguments: Arguments) throws {
        let value = try arguments.require(at: 1, named: "MODE")
        guard let mode = Framebuffer.RemapMode.allCases.first(where: { $0.name == value.lowercased() })
        else {
            throw CLIError.badValue(
                option: "mode", value: value,
                expected: Framebuffer.RemapMode.allCases.map(\.name).joined(separator: ", "))
        }
        try Framebuffer.setRemapMode(mode)
        Output.success("colour remap set to \(mode.name)")
    }

    /// Accept `60`, `0.6` and `60%` as the same thing.
    private func fraction(_ raw: String, named name: String) throws -> Double {
        let text = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
        guard let number = Double(text) else {
            throw CLIError.badValue(option: name, value: raw, expected: "0-100 or 0.0-1.0")
        }
        let value = raw.hasSuffix("%") || number > 1 ? number / 100 : number
        guard (0...1).contains(value) else {
            throw CLIError.badValue(option: name, value: raw, expected: "a value from 0 to 100")
        }
        return value
    }
}
