import AwesomeDisplayCore
import Foundation

/// `awesomedisplay hidpi` -- HiDPI on displays macOS will not offer it for.
struct HiDPICommand: Command {
    static let name = "hidpi"
    static let summary = "Enable HiDPI on a display that macOS does not offer it for"
    static let usage = """
        awesomedisplay hidpi status [--all]
            Which displays have HiDPI, and which are candidates.

        awesomedisplay hidpi enable [--display <sel>] [--size <WxH>] [--seconds <N>]
            Render the desktop on a HiDPI virtual display and mirror this one
            onto it. Lasts while the command runs; Ctrl-C puts it back.

              --size      logical desktop size, default half the native pixels
              --seconds   stop after N seconds instead of waiting for Ctrl-C

        awesomedisplay hidpi override [--display <sel>] [--out <dir>] [--install]
            The persistent route: generate the display override plist that
            makes macOS offer HiDPI by itself. Writes to a temporary directory
            and prints the path unless --install is given; installing needs
            root and takes effect after a restart.
        """

    func run(_ arguments: Arguments) throws {
        switch arguments.positional.first ?? "status" {
        case "status": try status(arguments)
        case "enable", "on": try enable(arguments)
        case "override", "plist": try override(arguments)
        default: throw CLIError.unknownCommand("hidpi \(arguments.positional[0])")
        }
    }

    // MARK: status

    private func status(_ arguments: Arguments) throws {
        var rows: [[String]] = [["DISPLAY", "NATIVE", "HIDPI", "2X DESKTOP WOULD BE"]]
        for display in DisplayRegistry.displays() {
            let native = String(
                format: "%.0fx%.0f", display.pixelSize.width, display.pixelSize.height)
            let candidate = HiDPIEnabler.isCandidate(display)
            let suggestion =
                candidate
                ? {
                    let resolution = HiDPIEnabler.hiDPIResolution(
                        forPixelWidth: Int(display.pixelSize.width),
                        pixelHeight: Int(display.pixelSize.height))
                    return "\(resolution.width)x\(resolution.height)"
                }() : "—"

            rows.append([
                display.name, native,
                display.hasScaledResolutions
                    ? Output.styled("yes", .green)
                    : (candidate
                        ? Output.styled("no -- candidate", .yellow) : Output.styled("n/a", .dim)),
                suggestion,
            ])
        }
        Output.table(rows)
        print("")
        print(
            Output.styled(
                "Candidates can get HiDPI two ways: `hidpi enable` (instant, lasts while "
                    + "the command runs) or `hidpi override` (permanent, needs root and a "
                    + "restart).", .dim))
    }

    // MARK: enable

    private func enable(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)

        if display.hasScaledResolutions {
            Output.warn("\(display.name) already has HiDPI modes; doing this anyway")
        }

        var logical: VirtualDisplay.Specification.Resolution?
        if let size = arguments.string("size") {
            let parts = size.lowercased().split(separator: "x")
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else {
                throw CLIError.badValue(option: "size", value: size, expected: "WIDTHxHEIGHT")
            }
            logical = VirtualDisplay.Specification.Resolution(width: width, height: height)
        }

        let enabler = try HiDPIEnabler(target: display, logicalSize: logical)

        Output.success("\(display.name) is now rendering at 2x")
        Output.detail(
            "desktop size",
            String(format: "%.0fx%.0f pt", enabler.logicalSize.width, enabler.logicalSize.height))
        Output.detail(
            "pixels driven",
            String(format: "%.0fx%.0f", enabler.pixelSize.width, enabler.pixelSize.height))
        Output.detail("virtual display", "\(enabler.virtualDisplay.displayID)")

        if let seconds = try arguments.double("seconds") {
            Thread.sleep(forTimeInterval: seconds)
            enabler.stop()
            Output.success("\(display.name) restored")
            return
        }

        print("")
        print(Output.styled("Press Ctrl-C to put \(display.name) back.", .dim))

        let semaphore = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { semaphore.signal() }
        source.resume()
        signal(SIGINT, SIG_IGN)
        semaphore.wait()

        enabler.stop()
        print("")
        Output.success("\(display.name) restored")
    }

    // MARK: override

    private func override(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let resolutions = DisplayOverride.suggestedScaleResolutions(for: display)
        guard !resolutions.isEmpty else {
            throw DisplayError.unsupported(
                "\(display.name) reports no usable pixel size to build an override from")
        }

        let plist = DisplayOverride.plist(for: display, scaleResolutions: resolutions)
        let paths = DisplayOverride.path(for: display)

        Output.heading("Display override for \(display.name)")
        Output.detail("vendor / product", String(format: "0x%04X / 0x%04X", display.vendorID,
                                                 display.productID))
        Output.detail("installs to", paths.file)
        Output.detail(
            "HiDPI modes",
            resolutions.map { "\($0.width)x\($0.height)" }.joined(separator: ", "))

        if arguments.flag("install") {
            guard DisplayOverride.canInstall else {
                throw DisplayError.unsupported(
                    "installing writes to /Library/Displays -- re-run with sudo")
            }
            let written = try DisplayOverride.write(
                plist, for: display, into: DisplayOverride.overridesDirectory)
            Output.success("installed to \(written)")
            Output.warn("restart for macOS to pick this up")
            return
        }

        let root =
            arguments.string("out", "o")
            ?? NSTemporaryDirectory().appending("awesomedisplay-overrides")
        let written = try DisplayOverride.write(plist, for: display, into: root)
        Output.success("wrote \(written)")
        print("")
        print("To install it:")
        print("  sudo mkdir -p \(paths.directory)")
        print("  sudo cp \(written) \(paths.file)")
        print("  # then restart")
        print("")
        print(
            Output.styled(
                "This edits a system directory and needs a restart. "
                    + "`hidpi enable` does the same thing with no permanent changes.", .dim))
    }
}
