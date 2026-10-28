import AwesomeDisplayCore
import CoreGraphics
import Foundation

/// `awesomedisplay list` -- every display macOS can see.
struct ListCommand: Command {
    static let name = "list"
    static let summary = "List connected displays"
    static let usage = """
        awesomedisplay list [--verbose] [--json]

          --verbose   include EDID identity, physical size and HDR state
          --json      machine-readable output
        """

    func run(_ arguments: Arguments) throws {
        let displays = DisplayRegistry.displays()
        guard !displays.isEmpty else {
            Output.warn("no displays are online")
            return
        }

        if arguments.flag("json") {
            Output.json(displays.enumerated().map { index, display in
                var object: [String: Any] = [
                    "index": index + 1,
                    "id": display.id,
                    "name": display.name,
                    "builtin": display.isBuiltin,
                    "main": display.isMain,
                    "active": display.isActive,
                    "virtual": display.isVirtual,
                    "airplay": display.isAirPlay,
                    "vendorID": display.vendorID,
                    "productID": display.productID,
                    "serialNumber": display.serialNumber,
                    "resolution": [
                        "points": ["width": display.bounds.width, "height": display.bounds.height],
                        "pixels": [
                            "width": display.pixelSize.width, "height": display.pixelSize.height,
                        ],
                        "backingScaleFactor": display.backingScaleFactor,
                    ],
                    "origin": ["x": display.bounds.origin.x, "y": display.bounds.origin.y],
                    "rotation": display.rotation,
                    "mirrored": display.isMirrored,
                    "hasScaledResolutions": display.hasScaledResolutions,
                    "supportsHDR": display.supportsHDR,
                    "hdrEnabled": display.isHDREnabled,
                ]
                if let uuid = display.uuid { object["uuid"] = uuid.uuidString }
                if let diagonal = display.diagonalInches { object["diagonalInches"] = diagonal }
                if let ppi = display.ppi { object["ppi"] = ppi }
                if let mirrors = display.mirrorsDisplay { object["mirrorsDisplay"] = mirrors }
                return object
            })
            return
        }

        var rows: [[String]] = [["#", "ID", "NAME", "RESOLUTION", "SCALE", "HIDPI", "FLAGS"]]
        for (index, display) in displays.enumerated() {
            rows.append([
                "\(index + 1)",
                "\(display.id)",
                display.name,
                resolutionText(display),
                String(format: "%.0fx", display.backingScaleFactor),
                display.hasScaledResolutions ? "yes" : Output.styled("no", .yellow),
                flagsText(display),
            ])
        }
        Output.table(rows)

        guard arguments.flag("verbose", "v") else { return }

        for (index, display) in displays.enumerated() {
            print("")
            Output.heading("[\(index + 1)] \(display.name)")
            Output.detail("display ID", "\(display.id)")
            if let uuid = display.uuid { Output.detail("UUID", uuid.uuidString) }
            Output.detail(
                "EDID identity",
                String(
                    format: "vendor 0x%04X  product 0x%04X  serial 0x%08X", display.vendorID,
                    display.productID, display.serialNumber))
            if let week = display.weekOfManufacture, let year = display.yearOfManufacture {
                Output.detail("manufactured", "week \(week) of \(year)")
            }
            Output.detail(
                "desktop bounds",
                String(
                    format: "%.0fx%.0f at (%.0f, %.0f)", display.bounds.width,
                    display.bounds.height, display.bounds.origin.x, display.bounds.origin.y))
            Output.detail(
                "backing store",
                String(format: "%.0fx%.0f px", display.pixelSize.width, display.pixelSize.height))
            if display.physicalSize.width > 0 {
                var physical = String(
                    format: "%.0f x %.0f mm", display.physicalSize.width,
                    display.physicalSize.height)
                if let diagonal = display.diagonalInches {
                    physical += String(format: "  (%.1f\" diagonal", diagonal)
                    if let ppi = display.ppi { physical += String(format: ", %.0f ppi", ppi) }
                    physical += ")"
                }
                Output.detail("physical size", physical)
            }
            Output.detail("rotation", "\(Int(display.rotation))°")
            Output.detail(
                "HiDPI modes",
                display.hasScaledResolutions
                    ? "offered by macOS"
                    : Output.styled("none -- candidate for `hidpi enable`", .yellow))
            Output.detail(
                "HDR",
                display.supportsHDR
                    ? (display.isHDREnabled ? "supported, on" : "supported, off")
                    : "not supported")
            if let mirrors = display.mirrorsDisplay {
                Output.detail("mirroring", "display \(mirrors)")
            }
        }
    }

    private func resolutionText(_ display: DisplayInfo) -> String {
        let points = String(format: "%.0fx%.0f", display.bounds.width, display.bounds.height)
        let pixels = String(format: "%.0fx%.0f", display.pixelSize.width, display.pixelSize.height)
        return points == pixels ? points : "\(points) (\(pixels) px)"
    }

    private func flagsText(_ display: DisplayInfo) -> String {
        var flags: [String] = []
        if display.isMain { flags.append("main") }
        if display.isBuiltin { flags.append("built-in") }
        if display.isVirtual { flags.append("virtual") }
        if display.isAirPlay { flags.append("airplay") }
        if display.isMirrored { flags.append("mirrored") }
        if !display.isActive { flags.append("inactive") }
        if display.isAsleep { flags.append("asleep") }
        return flags.joined(separator: ",")
    }
}
