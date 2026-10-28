import AwesomeDisplayCore
import Foundation

/// One subcommand.
protocol Command {
    static var name: String { get }
    static var summary: String { get }
    static var usage: String { get }
    init()
    func run(_ arguments: Arguments) throws
}

extension Command {
    /// Resolve the `--display` option, defaulting to the main display.
    func targetDisplay(_ arguments: Arguments) throws -> DisplayInfo {
        if let selector = arguments.string("display", "d") {
            return try DisplayRegistry.resolve(selector)
        }
        return try DisplayRegistry.defaultDisplay()
    }

    /// Resolve `--display`, or every online display when `--all` is given.
    func targetDisplays(_ arguments: Arguments) throws -> [DisplayInfo] {
        if arguments.flag("all", "a") { return DisplayRegistry.displays() }
        return [try targetDisplay(arguments)]
    }
}

/// The subcommand table.
enum Registry {
    static let commands: [any Command.Type] = [
        DoctorCommand.self,
        ListCommand.self,
        ModesCommand.self,
        EDIDCommand.self,
        DDCCommand.self,
        DummyCommand.self,
        BrightnessCommand.self,
        HiDPICommand.self,
        ColorCommand.self,
        DisplayCommand.self,
    ]

    static func command(named name: String) -> (any Command.Type)? {
        commands.first { $0.name == name }
    }

    static func printUsage() {
        print(
            """
            \(Output.styled("awesomedisplay", .bold)) -- display control for macOS

            \(Output.styled("USAGE", .bold))
              awesomedisplay <command> [options]

            \(Output.styled("COMMANDS", .bold))
            """)
        let width = commands.map { $0.name.count }.max() ?? 12
        for command in commands {
            let name = command.name.padding(toLength: width + 2, withPad: " ", startingAt: 0)
            print("  \(Output.styled(name, .cyan))\(command.summary)")
        }
        print(
            """

            \(Output.styled("COMMON OPTIONS", .bold))
              --display, -d <sel>  which display: an index from `list`, "main",
                                   "builtin", "external", an ID, a UUID or part of the name
              --all, -a            every online display
              --json               machine-readable output

            Run `awesomedisplay <command> --help` for a command's own options.
            """)
    }
}
