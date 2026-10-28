import AwesomeDisplayCore
import CoreGraphics
import Foundation

/// `awesomedisplay dummy` -- create a virtual display.
struct DummyCommand: Command {
    static let name = "dummy"
    static let summary = "Create a virtual display (a \"dummy\" screen)"
    static let usage = """
        awesomedisplay dummy list
            Saved virtual displays and whether each is on.

        awesomedisplay dummy add [options]
            Save a virtual display and switch it on. It is remembered, so it
            comes back whenever something is running to hold it.

        awesomedisplay dummy on <name>
        awesomedisplay dummy off <name>
            Flip a saved display. The menu-bar app picks this up immediately;
            with nothing resident running there is nobody to hold it, and the
            setting just waits.

        awesomedisplay dummy remove <name>
            Forget a saved display.

        awesomedisplay dummy create [options]
            A throwaway display held by this terminal, not saved. Ends with
            the command.

          --resolution <WxH>   repeatable via commas: 3840x2160,1920x1080
          --refresh <HZ>       comma-separated list, default 60
          --name <NAME>        what macOS calls it
          --diagonal <INCHES>  physical size, default 27. Smaller means higher
                               DPI, which is what earns a display HiDPI modes.
          --no-hidpi           offer native modes only, no 2x backing store
          --allow-16k          raise the backing-store cap from 8192 to 16384
          --seconds <N>        exit after N seconds instead of waiting for Ctrl-C

        The display exists only while this command runs: it is owned by the
        process, and quitting disconnects it. Leave the command running, or
        use --seconds for a scripted test.

        awesomedisplay dummy list
            Every virtual display macOS reports, whoever created it.
        """

    func run(_ arguments: Arguments) throws {
        switch arguments.positional.first ?? "list" {
        case "create", "new": try create(arguments)
        case "add", "save": try add(arguments)
        case "on", "enable": try setEnabled(true, arguments)
        case "off", "disable": try setEnabled(false, arguments)
        case "remove", "delete": try remove(arguments)
        case "list": try list(arguments)
        default: throw CLIError.unknownCommand("dummy \(arguments.positional[0])")
        }
    }

    private func list(_ arguments: Arguments) throws {
        let manager = VirtualDisplayManager.shared
        let saved = manager.saved
        let live = VirtualDisplayManager.allVirtualDisplays()

        if saved.isEmpty {
            print("No saved virtual displays. `dummy add` creates one.")
        } else {
            var rows: [[String]] = [["", "NAME", "CONFIGURED", "STATE"]]
            for definition in saved {
                // "enabled but not connected" is the normal state when nothing
                // resident is running, and saying so avoids it looking broken.
                let connectedNow = live.contains {
                    $0.serialNumber == definition.specification.serialNumber
                }
                let state: String
                if connectedNow {
                    state = Output.styled("on", .green)
                } else if definition.isEnabled {
                    state = Output.styled("on (nothing is holding it)", .yellow)
                } else {
                    state = Output.styled("off", .dim)
                }
                rows.append([
                    definition.isEnabled ? "●" : "○", definition.name, definition.summary, state,
                ])
            }
            Output.table(rows)
        }

        let unmanaged = live.filter { display in
            !saved.contains { $0.specification.serialNumber == display.serialNumber }
        }
        guard !unmanaged.isEmpty else { return }
        print("")
        Output.heading("Virtual displays owned by something else")
        for display in unmanaged {
            print(
                "  \(display.name)  "
                    + String(format: "%.0fx%.0f", display.bounds.width, display.bounds.height))
        }
    }

    // MARK: Saved displays

    private func add(_ arguments: Arguments) throws {
        guard VirtualDisplayManager.isSupported else {
            throw DisplayError.virtualDisplayUnavailable
        }
        let specification = try specification(from: arguments)
        let definition = try VirtualDisplayManager.shared.add(specification)

        Output.success("saved \"\(definition.name)\" and switched it on")
        Output.detail("configured", definition.summary)
        if let id = VirtualDisplayManager.shared.displayID(for: definition.id) {
            Output.detail("display ID", "\(id)")
        }
        print("")
        print(
            Output.styled(
                "This process is about to exit, so the display goes with it. "
                    + "Run the menu-bar app to have it held for real.", .dim))
    }

    private func setEnabled(_ enabled: Bool, _ arguments: Arguments) throws {
        let definition = try resolveDefinition(arguments)
        try VirtualDisplayManager.shared.setEnabled(enabled, for: definition.id)
        Output.success("\(definition.name) switched \(enabled ? "on" : "off")")
        if enabled {
            print(
                Output.styled(
                    "The menu-bar app connects it immediately. Without it, nothing is "
                        + "running to hold the display.", .dim))
        }
    }

    private func remove(_ arguments: Arguments) throws {
        let definition = try resolveDefinition(arguments)
        VirtualDisplayManager.shared.remove(id: definition.id)
        Output.success("forgot \(definition.name)")
    }

    /// Match a saved display by name, or by position in `dummy list`.
    private func resolveDefinition(_ arguments: Arguments) throws -> VirtualDisplayDefinition {
        let selector = try arguments.require(at: 1, named: "NAME")
        let saved = VirtualDisplayManager.shared.saved
        guard !saved.isEmpty else {
            throw DisplayError.invalidArgument("no saved virtual displays")
        }
        if let index = Int(selector), index >= 1, index <= saved.count {
            return saved[index - 1]
        }
        let matches = saved.filter { $0.name.lowercased().contains(selector.lowercased()) }
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            throw DisplayError.invalidArgument(
                "\"\(selector)\" matches \(matches.count): "
                    + matches.map(\.name).joined(separator: ", "))
        }
        throw DisplayError.invalidArgument(
            "no saved virtual display matches \"\(selector)\"; have: "
                + saved.map(\.name).joined(separator: ", "))
    }

    private func create(_ arguments: Arguments) throws {
        guard VirtualDisplayManager.isSupported else {
            throw DisplayError.virtualDisplayUnavailable
        }

        var specification = try specification(from: arguments)
        // A throwaway gets a fresh identity every run, so macOS does not
        // reuse the arrangement it remembered for a previous one. Saved
        // displays want the opposite and keep theirs.
        specification.serialNumber = UInt32.random(in: 2...UInt32.max)

        let display = try VirtualDisplay(specification)
        let resolutions = specification.resolutions
        let refreshRates = specification.refreshRates

        let info = settledInfo(for: display, expectingHiDPI: specification.hiDPI)

        Output.success("created \"\(specification.name)\" as display \(display.displayID)")
        Output.detail(
            "resolutions",
            resolutions.map { "\($0.width)x\($0.height)" }.joined(separator: ", "))
        Output.detail("refresh rates", refreshRates.map { "\($0) Hz" }.joined(separator: ", "))
        Output.detail(
            "reported size",
            String(format: "%.0fx%.0f pt, %.0fx%.0f px", info.bounds.width, info.bounds.height,
                   info.pixelSize.width, info.pixelSize.height))
        if let diagonal = info.diagonalInches, let ppi = info.ppi {
            Output.detail("physical", String(format: "%.1f\" at %.0f ppi", diagonal, ppi))
        }

        guard specification.hiDPI else {
            Output.detail("HiDPI", "not requested")
            return
        }

        // Whether a 2x mode exists is a fact about the display; whether it is
        // the current one is a decision macOS makes from pixel density, and it
        // can take a few seconds after creation. Report both.
        let modes = (try? DisplayModes.all(for: display.displayID)) ?? []
        let hiDPIModes = modes.filter(\.isHiDPI)

        if info.backingScaleFactor > 1.5 {
            Output.detail("HiDPI", Output.styled("active (2x backing store)", .green))
        } else if !hiDPIModes.isEmpty {
            Output.detail(
                "HiDPI",
                Output.styled("\(hiDPIModes.count) modes available, none active yet", .yellow))
            let largest = hiDPIModes.max { $0.pixelWidth < $1.pixelWidth }
            if let largest {
                Output.detail(
                    "  largest 2x mode",
                    "\(largest.resolutionText) (\(largest.pixelWidth)x\(largest.pixelHeight) px), "
                        + "apply with `modes set --index \(largest.id) -d \(display.displayID)`")
            }
        } else {
            Output.detail("HiDPI", Output.styled("requested, but no 2x mode was created", .yellow))
            Output.detail(
                "  why",
                String(format: "%.0f ppi", info.ppi ?? 0)
                    + " is too low -- use a smaller --diagonal to raise the density")
        }

        if let seconds = try arguments.double("seconds") {
            Output.detail("lifetime", String(format: "%.0f seconds", seconds))
            Thread.sleep(forTimeInterval: seconds)
            Output.success("removed display \(display.displayID)")
            return
        }

        print("")
        print(Output.styled("The display exists while this runs. Press Ctrl-C to remove it.", .dim))

        // Hold the display open. The manager owns the strong reference; this
        // just keeps the process alive.
        let semaphore = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { semaphore.signal() }
        source.resume()
        signal(SIGINT, SIG_IGN)
        semaphore.wait()

        print("")
        Output.success("removed display \(display.displayID)")
    }

    /// Build a specification from the shared options.
    private func specification(from arguments: Arguments) throws
        -> VirtualDisplay.Specification
    {
        VirtualDisplay.Specification(
            name: arguments.string("name") ?? "Awesome Virtual Display",
            resolutions: try parseResolutions(arguments.string("resolution", "r") ?? "1920x1080"),
            refreshRates: try parseRefreshRates(arguments.string("refresh") ?? "60"),
            hiDPI: !arguments.flag("no-hidpi"),
            diagonalInches: try arguments.double("diagonal") ?? 27,
            allow16K: arguments.flag("allow-16k"))
    }

    /// Wait for the window server to finish bringing the display up.
    ///
    /// Creation returns before the display has a mode: its size reads as zero
    /// and then as the native resolution, and only afterwards does it settle
    /// into the HiDPI mode if it qualifies. Reporting the first value seen
    /// would say "HiDPI off" for a display that is about to turn it on.
    private func settledInfo(for display: VirtualDisplay, expectingHiDPI: Bool) -> DisplayInfo {
        var info = display.info
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if info.pixelSize.width > 0, !expectingHiDPI || info.backingScaleFactor > 1.5 {
                return info
            }
            Thread.sleep(forTimeInterval: 0.05)
            info = display.info
        }
        return info
    }


    private func parseResolutions(_ text: String) throws
        -> [VirtualDisplay.Specification.Resolution]
    {
        try text.split(separator: ",").map { part in
            let dimensions = part.trimmingCharacters(in: .whitespaces).lowercased()
                .split(separator: "x")
            guard dimensions.count == 2, let width = Int(dimensions[0]),
                let height = Int(dimensions[1]), width > 0, height > 0
            else {
                throw CLIError.badValue(
                    option: "resolution", value: String(part), expected: "WIDTHxHEIGHT")
            }
            return VirtualDisplay.Specification.Resolution(width: width, height: height)
        }
    }

    private func parseRefreshRates(_ text: String) throws -> [Int] {
        try text.split(separator: ",").map { part in
            guard let rate = Int(part.trimmingCharacters(in: .whitespaces)), rate > 0 else {
                throw CLIError.badValue(
                    option: "refresh", value: String(part), expected: "a refresh rate in Hz")
            }
            return rate
        }
    }
}
