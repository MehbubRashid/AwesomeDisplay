import AwesomeDisplayCore
import Foundation

/// `awesomedisplay ddc` -- raw DDC/CI access to a monitor's own controls.
struct DDCCommand: Command {
    static let name = "ddc"
    static let summary = "Read and write a monitor's DDC/CI controls"
    static let usage = """
        awesomedisplay ddc probe [--display <sel>] [--all]
            Find the display's I2C service and see how much DDC/CI it does.
            Plenty of monitors accept commands but never answer them; those
            report as write-only and are fully controllable.

        awesomedisplay ddc caps [--display <sel>] [--raw] [--json]
            Fetch and decode the MCCS capability string.

        awesomedisplay ddc get <control> [--display <sel>] [--json]
        awesomedisplay ddc set <control> <value> [--display <sel>]
            Read or write one control. <control> is a name (brightness,
            contrast, volume, input, ...) or a hex code such as 0x10.
            <value> is absolute, or a percentage with a trailing %.

        awesomedisplay ddc save [--display <sel>]
            Commit volatile settings to the monitor's non-volatile memory.
            Not done automatically: most panels persist on their own and
            EEPROM writes are finite.

        Options:
          --patient   longer delays and more retries, for slow panels
        """

    func run(_ arguments: Arguments) throws {
        let subcommand = arguments.positional.first ?? "probe"
        switch subcommand {
        case "probe": try probe(arguments)
        case "caps", "capabilities": try capabilities(arguments)
        case "get": try get(arguments)
        case "set": try set(arguments)
        case "save": try save(arguments)
        default: throw CLIError.unknownCommand("ddc \(subcommand)")
        }
    }

    private func policy(_ arguments: Arguments) -> DDCController.Policy {
        arguments.flag("patient") ? .patient : .default
    }

    /// Require that the display accepts commands at all.
    ///
    /// Deliberately does not require that it answers them: a monitor that only
    /// takes writes is still fully controllable, and demanding a reply here
    /// would refuse to drive a display that works.
    private func requireWritable(_ controller: DDCController, _ display: DisplayInfo) throws {
        guard !controller.probeCapability().canWrite else { return }
        if let error = controller.lastProbeError { throw error }
        throw DisplayError.ddc(.readFailed)
    }

    /// Require that the display answers reads, for the things that need one.
    private func requireReadable(_ controller: DDCController, _ display: DisplayInfo) throws {
        try requireWritable(controller, display)
        guard !controller.canReadValues else { return }
        throw DisplayError.unsupported(
            "\(display.name) accepts DDC/CI commands but never answers them, so there is "
                + "nothing to read. Setting values still works.")
    }

    // MARK: probe

    private func probe(_ arguments: Arguments) throws {
        let displays =
            arguments.flag("all", "a") || arguments.string("display", "d") == nil
            ? DisplayRegistry.displays() : [try targetDisplay(arguments)]

        var rows: [[String]] = [["#", "DISPLAY", "AV SERVICE", "I2C", "DDC", "DETAIL"]]
        for (index, display) in displays.enumerated() {
            let candidate = AVServiceLocator.candidate(for: display)
            defer { if let candidate { IOObjectRelease(candidate.service) } }

            guard let candidate else {
                rows.append([
                    "\(index + 1)", display.name, Output.styled("none", .dim), "—", "—",
                    display.isBuiltin ? "built-in panel" : "no DCPAVServiceProxy found",
                ])
                continue
            }

            guard let controller = try? DDCController.open(for: display, policy: policy(arguments))
            else {
                rows.append([
                    "\(index + 1)", display.name, candidate.location, "—",
                    Output.styled("no", .yellow), "could not open the service",
                ])
                continue
            }

            let capability = controller.probeCapability()
            var detail = candidate.productName ?? ""
            var status: String

            switch capability {
            case .readWrite:
                status = Output.styled("read/write", .green)
                if let reply = try? controller.getVCP(VCP.luminance.code) {
                    detail = "brightness \(reply.current)/\(reply.maximum)"
                }
            case .writeOnly(.nullMessage):
                status = Output.styled("write-only", .cyan)
                detail = "takes commands, answers reads with a null message"
            case .writeOnly(.busVerifiedButSilent):
                status = Output.styled("write-only", .cyan)
                detail = "I2C bus verified, no reply to reads -- writes assumed to work"
            case .unavailable:
                status = Output.styled("none", .yellow)
                detail =
                    display.isBuiltin
                    ? "built-in panels do not speak DDC" : "nothing answering on this bus"
            }

            rows.append([
                "\(index + 1)", display.name, candidate.location,
                capability.canWrite ? String(format: "0x%02X", controller.chipAddress) : "—",
                status, detail,
            ])
        }
        Output.table(rows)

        print("")
        print(
            Output.styled(
                "write-only is a working display, not a failure: brightness, contrast, "
                    + "volume and input switching all apply. Only reading values back does "
                    + "not, so the value is remembered here instead.", .dim))
    }

    // MARK: caps

    private func capabilities(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let controller = try DDCController.open(for: display, policy: policy(arguments))
        try requireReadable(controller, display)
        let capabilities = try controller.capabilities()

        if arguments.flag("raw") {
            print(capabilities.raw)
            return
        }

        if arguments.flag("json") {
            Output.json([
                "display": display.name,
                "raw": capabilities.raw,
                "model": capabilities.model ?? "",
                "type": capabilities.type ?? "",
                "mccsVersion": capabilities.mccsVersion ?? "",
                "commands": capabilities.commands.sorted().map { String(format: "0x%02X", $0) },
                "controls": capabilities.vcpCodes.keys.sorted().map { code in
                    [
                        "code": String(format: "0x%02X", code),
                        "name": VCP.named(code: code).name,
                        "values": capabilities.values(for: code).map {
                            String(format: "0x%02X", $0)
                        },
                    ] as [String: Any]
                },
            ])
            return
        }

        Output.heading("\(display.name) -- MCCS capabilities")
        if let model = capabilities.model { Output.detail("model", model) }
        if let type = capabilities.type { Output.detail("type", type) }
        if let version = capabilities.mccsVersion { Output.detail("MCCS version", version) }
        Output.detail("controls", "\(capabilities.vcpCodes.count)")
        print("")

        var rows: [[String]] = [["CODE", "CONTROL", "VALUES"]]
        for code in capabilities.vcpCodes.keys.sorted() {
            let vcp = VCP.named(code: code)
            let values = capabilities.values(for: code)
            var text = ""
            if code == VCP.inputSource.code {
                text = values.map { value in
                    InputSource(rawValue: value)?.name ?? String(format: "0x%02X", value)
                }.joined(separator: ", ")
            } else if !values.isEmpty {
                text = values.map { String(format: "0x%02X", $0) }.joined(separator: " ")
            }
            rows.append([vcp.codeText, vcp.name, text])
        }
        Output.table(rows)
    }

    // MARK: get / set

    private func get(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let name = try arguments.require(at: 1, named: "CONTROL")
        guard let vcp = VCP.named(name) else {
            throw CLIError.badValue(
                option: "control", value: name,
                expected: "a control name (" + VCP.known.prefix(6).map(\.name).joined(
                    separator: ", ") + ", ...) or a hex code")
        }

        let controller = try DDCController.open(for: display, policy: policy(arguments))
        try requireReadable(controller, display)
        let reply = try controller.getVCP(vcp.code)

        if arguments.flag("json") {
            Output.json([
                "display": display.name, "control": vcp.name, "code": vcp.codeText,
                "current": reply.current, "maximum": reply.maximum,
                "percent": (reply.fraction * 100).rounded(),
                "enumerated": reply.isSetOfValues,
            ])
            return
        }

        if reply.isSetOfValues || !vcp.isContinuous {
            var text = String(format: "0x%02X", reply.current)
            if vcp.code == VCP.inputSource.code,
                let input = InputSource(rawValue: reply.current)
            {
                text = "\(input.name) (\(text))"
            } else if vcp.code == VCP.powerMode.code,
                let power = PowerMode(rawValue: reply.current)
            {
                text = "\(power.name) (\(text))"
            }
            print("\(display.name) \(vcp.name): \(text)")
        } else {
            print(
                "\(display.name) \(vcp.name): \(reply.current)/\(reply.maximum) "
                    + String(format: "(%.0f%%)", reply.fraction * 100))
        }
    }

    private func set(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let name = try arguments.require(at: 1, named: "CONTROL")
        let rawValue = try arguments.require(at: 2, named: "VALUE")
        guard let vcp = VCP.named(name) else {
            throw CLIError.badValue(
                option: "control", value: name, expected: "a control name or hex code")
        }

        let controller = try DDCController.open(for: display, policy: policy(arguments))
        try requireWritable(controller, display)

        let value = try resolve(rawValue, for: vcp, using: controller)
        try controller.setVCP(vcp.code, value: value)

        // DDC/CI has no acknowledgement, so read it back to say what actually
        // happened rather than what we asked for.
        if let reply = try? controller.getVCP(vcp.code) {
            if reply.current == value {
                Output.success("\(display.name) \(vcp.name) = \(describe(reply.current, vcp))")
            } else {
                Output.warn(
                    "asked for \(describe(value, vcp)) but \(display.name) reports "
                        + describe(reply.current, vcp))
            }
        } else {
            Output.success("sent \(vcp.name) = \(describe(value, vcp)) to \(display.name)")
        }
    }

    /// Turn what the user typed into a VCP value: `50%` scales against the
    /// control's maximum, a name resolves through the control's enum, and a
    /// bare number is taken literally.
    private func resolve(_ raw: String, for vcp: VCP, using controller: DDCController) throws
        -> UInt16
    {
        if raw.hasSuffix("%") {
            guard let percent = Double(raw.dropLast()), (0...100).contains(percent) else {
                throw CLIError.badValue(
                    option: "value", value: raw, expected: "a percentage from 0% to 100%")
            }
            let maximum = (try? controller.getVCP(vcp.code).maximum) ?? 100
            return UInt16((percent / 100 * Double(maximum)).rounded())
        }
        if vcp.code == VCP.inputSource.code, let input = InputSource.named(raw) {
            return input.rawValue
        }
        if vcp.code == VCP.powerMode.code, let power = PowerMode.named(raw) {
            if power.mayNeedPhysicalWake {
                Output.warn(
                    "\(power.name) may not be wakeable over DDC -- "
                        + "the display could need its own power button")
            }
            return power.rawValue
        }
        if raw.hasPrefix("0x"), let value = UInt16(raw.dropFirst(2), radix: 16) { return value }
        guard let value = UInt16(raw) else {
            throw CLIError.badValue(
                option: "value", value: raw, expected: "a number, a percentage, or a value name")
        }
        return value
    }

    private func describe(_ value: UInt16, _ vcp: VCP) -> String {
        if vcp.code == VCP.inputSource.code, let input = InputSource(rawValue: value) {
            return input.name
        }
        if vcp.code == VCP.powerMode.code, let power = PowerMode(rawValue: value) {
            return power.name
        }
        return "\(value)"
    }

    // MARK: save

    private func save(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let controller = try DDCController.open(for: display, policy: policy(arguments))
        try requireWritable(controller, display)
        try controller.saveSettings()
        Output.success("asked \(display.name) to save its current settings")
    }
}
