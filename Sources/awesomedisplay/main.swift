import AwesomeDisplayCore
import Foundation

let version = "0.1.0"

var raw = Array(CommandLine.arguments.dropFirst())

if raw.isEmpty || raw.first == "--help" || raw.first == "-h" || raw.first == "help" {
    Registry.printUsage()
    exit(raw.isEmpty ? 1 : 0)
}

if raw.first == "--version" || raw.first == "version" {
    print("awesomedisplay \(version)")
    exit(0)
}

let commandName = raw.removeFirst()

guard let commandType = Registry.command(named: commandName) else {
    Output.failure("unknown command: \(commandName)")
    print("")
    Registry.printUsage()
    exit(1)
}

if raw.contains("--help") || raw.contains("-h") {
    print(commandType.usage)
    exit(0)
}

do {
    try commandType.init().run(Arguments(raw))
} catch let error as DisplayError {
    Output.failure(error.description)
    exit(1)
} catch let error as CLIError {
    Output.failure(error.description)
    print("")
    print(commandType.usage)
    exit(1)
} catch {
    Output.failure("\(error)")
    exit(1)
}
