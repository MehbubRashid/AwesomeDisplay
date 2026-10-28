import AwesomeDisplayCore
import Foundation

/// `awesomedisplay modes` -- every resolution the window server knows,
/// including the ones System Settings hides.
struct ModesCommand: Command {
    static let name = "modes"
    static let summary = "List display modes, including hidden resolutions"
    static let usage = """
        awesomedisplay modes [--display <sel>] [--hidden] [--all] [--json]

          --hidden    only the modes the public API will not hand out
          --visible   only the modes the public API offers
          --json      machine-readable output

        awesomedisplay modes set <WIDTHxHEIGHT[@HZ]> [--display <sel>] [--hidpi] [--permanent]
        awesomedisplay modes set --index <N> [--display <sel>] [--permanent]

          --hidpi       require a 2x mode
          --permanent   persist across reboots instead of this session only

        Changing resolution is reverted automatically if the configuration is
        never completed, so a mode that blanks the panel recovers on its own.
        """

    func run(_ arguments: Arguments) throws {
        if arguments.positional.first == "set" {
            try set(arguments)
            return
        }
        try list(arguments)
    }

    // MARK: Listing

    private func list(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        var modes = try DisplayModes.all(for: display.id)

        if arguments.flag("hidden") { modes = modes.filter { !$0.isPublic } }
        if arguments.flag("visible") { modes = modes.filter(\.isPublic) }

        if arguments.flag("json") {
            Output.json([
                "display": ["id": display.id, "name": display.name],
                "modes": modes.map { mode in
                    [
                        "index": mode.id,
                        "modeNumber": mode.modeNumber,
                        "width": mode.width,
                        "height": mode.height,
                        "pixelWidth": mode.pixelWidth,
                        "pixelHeight": mode.pixelHeight,
                        "scale": mode.scale,
                        "refreshRate": mode.refreshRate,
                        "bitsPerPixel": mode.bitsPerPixel,
                        "hiDPI": mode.isHiDPI,
                        "current": mode.isCurrent,
                        "safe": mode.isSafe,
                        "public": mode.isPublic,
                        "native": mode.isNative,
                        "mirrorOnly": mode.isMirrorOnly,
                        "proMotion": mode.isProMotion,
                        "variableRefreshRate": mode.isVariableRefreshRate,
                        "minimumRefreshRate": mode.minimumRefreshRate ?? 0,
                        "flags": mode.flags,
                        "hiddenReasons": mode.hiddenReasons,
                    ] as [String: Any]
                },
            ])
            return
        }

        Output.heading("\(display.name) -- \(modes.count) modes")

        var rows: [[String]] = [["#", "RESOLUTION", "PIXELS", "REFRESH", "BPP", "SHOWN", "NOTES"]]
        for mode in modes {
            var notes = mode.hiddenReasons
            if mode.isProMotion { notes.insert("ProMotion", at: 0) }
            else if mode.isVariableRefreshRate { notes.insert("VRR", at: 0) }
            if mode.isCurrent { notes.insert("current", at: 0) }

            rows.append([
                "\(mode.id)",
                mode.isCurrent
                    ? Output.styled(mode.resolutionText, .cyan) : mode.resolutionText,
                "\(mode.pixelWidth)x\(mode.pixelHeight)",
                mode.refreshRateText,
                "\(mode.bitsPerPixel)",
                mode.isPublic ? "yes" : Output.styled("no", .yellow),
                notes.joined(separator: ", "),
            ])
        }
        Output.table(rows)

        let hiddenCount = modes.filter { !$0.isPublic }.count
        if hiddenCount > 0 && !arguments.flag("hidden") {
            print("")
            print(
                Output.styled(
                    "\(hiddenCount) of these are not offered by the public API "
                        + "-- apply one with `modes set --index <#>`", .dim))
        }
    }

    // MARK: Applying

    private func set(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let modes = try DisplayModes.all(for: display.id)
        let permanently = arguments.flag("permanent")

        let chosen: DisplayMode
        if let index = try arguments.int("index", "i") {
            guard let mode = modes.first(where: { $0.id == index }) else {
                throw CLIError.badValue(
                    option: "index", value: "\(index)",
                    expected: "a mode index from `awesomedisplay modes`")
            }
            chosen = mode
        } else {
            let spec = try arguments.require(at: 1, named: "WIDTHxHEIGHT[@HZ]")
            let (width, height, refreshRate) = try Self.parse(spec)
            let hiDPI = arguments.flag("hidpi") ? true : nil
            guard
                let mode = DisplayModes.match(
                    in: modes, width: width, height: height, refreshRate: refreshRate, hiDPI: hiDPI)
            else {
                throw DisplayError.invalidArgument(
                    "\(display.name) has no \(spec) mode"
                        + (arguments.flag("hidpi") ? " with HiDPI" : ""))
            }
            chosen = mode
        }

        if chosen.isCurrent {
            Output.success("\(display.name) is already at \(describe(chosen))")
            return
        }

        try DisplayModes.apply(modeIndex: chosen.id, to: display.id, permanently: permanently)
        Output.success(
            "\(display.name) set to \(describe(chosen))"
                + (permanently ? " (permanent)" : " (this session)"))
    }

    private func describe(_ mode: DisplayMode) -> String {
        "\(mode.resolutionText) at \(mode.refreshRateText)"
            + (mode.isPublic ? "" : " [hidden mode]")
    }

    /// Parse `3440x1440` or `3440x1440@100`.
    static func parse(_ spec: String) throws -> (width: Int, height: Int, refreshRate: Int?) {
        let parts = spec.split(separator: "@", maxSplits: 1)
        let dimensions = parts[0].lowercased().split(separator: "x")
        guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1])
        else {
            throw CLIError.badValue(
                option: "resolution", value: spec, expected: "WIDTHxHEIGHT or WIDTHxHEIGHT@HZ")
        }
        var refreshRate: Int?
        if parts.count == 2 {
            guard let rate = Int(parts[1]) else {
                throw CLIError.badValue(
                    option: "resolution", value: spec, expected: "an integer refresh rate after @")
            }
            refreshRate = rate
        }
        return (width, height, refreshRate)
    }
}
