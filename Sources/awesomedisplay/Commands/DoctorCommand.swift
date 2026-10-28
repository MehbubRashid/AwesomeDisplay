import AwesomeDisplayCore
import Foundation

/// `awesomedisplay doctor` -- what this macOS build still lets us do.
struct DoctorCommand: Command {
    static let name = "doctor"
    static let summary = "Check which private APIs this macOS build exports"
    static let usage = """
        awesomedisplay doctor [--verbose] [--json]

          --verbose   list every symbol, not just the missing ones
          --json      machine-readable output
        """

    func run(_ arguments: Arguments) throws {
        let report = Doctor.run()

        if arguments.flag("json") {
            Output.json([
                "os": report.osVersion,
                "architecture": report.architecture,
                "healthy": report.isHealthy,
                "virtualDisplayClasses": report.virtualDisplayClassesAvailable,
                "available": report.availableProbes,
                "total": report.totalProbes,
                "groups": report.groups.map { group in
                    [
                        "name": group.name,
                        "available": group.available,
                        "total": group.probes.count,
                        "symbols": group.probes.map { probe in
                            [
                                "name": probe.name,
                                "framework": probe.framework,
                                "available": probe.isAvailable,
                                "usedFor": probe.usedFor,
                            ] as [String: Any]
                        },
                    ] as [String: Any]
                },
            ])
            return
        }

        let verbose = arguments.flag("verbose", "v")

        Output.heading("awesomedisplay doctor")
        Output.detail("macOS", report.osVersion)
        Output.detail("architecture", report.architecture)
        Output.detail(
            "private symbols", "\(report.availableProbes) of \(report.totalProbes) available")
        Output.detail(
            "CGVirtualDisplay",
            report.virtualDisplayClassesAvailable
                ? Output.styled("present", .green) : Output.styled("MISSING", .red))
        print("")

        for group in report.groups {
            let status =
                group.isComplete
                ? Output.styled("ok", .green)
                : Output.styled("\(group.available)/\(group.probes.count)", .yellow)
            print("\(Output.styled(group.name, .bold))  \(status)")

            let shown = verbose ? group.probes : group.probes.filter { !$0.isAvailable }
            for probe in shown {
                let mark =
                    probe.isAvailable
                    ? Output.styled("·", .dim) : Output.styled("✗", .red)
                let name = probe.name.padding(toLength: 48, withPad: " ", startingAt: 0)
                print("  \(mark) \(name)\(Output.styled(probe.usedFor, .dim))")
            }
            if !verbose && group.isComplete { print("") } else if !shown.isEmpty { print("") }
        }

        if report.isHealthy {
            Output.success("every private API this tool needs is present")
        } else {
            Output.warn(
                "\(report.missing.count) symbol(s) missing -- the features listed above will be unavailable"
            )
        }
    }
}
