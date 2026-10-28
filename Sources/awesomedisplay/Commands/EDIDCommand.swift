import AwesomeDisplayCore
import Foundation

/// `awesomedisplay edid` -- read and decode a display's EDID.
struct EDIDCommand: Command {
    static let name = "edid"
    static let summary = "Read and decode a display's EDID"
    static let usage = """
        awesomedisplay edid [--display <sel>] [--raw] [--out <file>] [--json]

          --raw       print the blob as hex instead of decoding it
          --out       write the raw bytes to a file
          --json      machine-readable output

        awesomedisplay edid parse <file>     decode an EDID from disk

        awesomedisplay edid apply <file> [--display <sel>] [--force]
            Override the EDID macOS sees for a display, without writing
            anything to the monitor. Unplugging the display undoes it.
            Checksums are recalculated, and a blob that fails to parse is
            rejected unless --force is given.

        awesomedisplay edid revert [--display <sel>]
            Go back to the display's real EDID.

        Nothing here writes to the monitor's EEPROM. A destructive panel write
        is deliberately not implemented: it is the one operation in DDC-land
        that can leave a display permanently unusable.
        """

    func run(_ arguments: Arguments) throws {
        switch arguments.positional.first {
        case "apply":
            try apply(arguments)
            return
        case "revert":
            try revert(arguments)
            return
        default:
            break
        }

        let result: EDIDReader.Result
        let label: String

        if arguments.positional.first == "parse" {
            let path = try arguments.require(at: 1, named: "FILE")
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            result = EDIDReader.Result(edid: try EDIDParser.parse(data), source: .ioRegistry)
            label = path
        } else {
            let display = try targetDisplay(arguments)
            result = try EDIDReader.read(for: display)
            label = display.name
        }

        let edid = result.edid

        if let path = arguments.string("out", "o") {
            try edid.raw.write(to: URL(fileURLWithPath: path))
            Output.success("wrote \(edid.raw.count) bytes to \(path)")
            return
        }

        if arguments.flag("raw") {
            print(hexDump(edid.raw))
            return
        }

        if arguments.flag("json") {
            Output.json(json(for: edid, source: result.source, label: label))
            return
        }

        Output.heading("\(label) -- EDID \(edid.version.major).\(edid.version.minor)")
        Output.detail("read from", result.source.rawValue)
        Output.detail("manufacturer", edid.manufacturerID)
        Output.detail("product code", String(format: "0x%04X (%d)", edid.productCode, edid.productCode))
        Output.detail(
            "serial", String(format: "0x%08X (%d)", edid.serialNumber, edid.serialNumber))
        if let text = edid.serialText { Output.detail("serial string", text) }
        if let name = edid.monitorName { Output.detail("monitor name", name) }
        if let week = edid.weekOfManufacture {
            Output.detail("manufactured", "week \(week) of \(edid.yearOfManufacture)")
        } else {
            Output.detail("model year", "\(edid.yearOfManufacture)")
        }
        Output.detail("signal", edid.isDigital ? "digital" : "analog")
        if let interface = edid.videoInterface { Output.detail("interface", interface.name) }
        if let depth = edid.bitDepth { Output.detail("bit depth", "\(depth) bits per colour") }

        let size = edid.physicalSizeMillimetres
        if size.width > 0 {
            var text = String(format: "%.0f x %.0f mm", size.width, size.height)
            if let diagonal = edid.diagonalInches { text += String(format: " (%.1f\")", diagonal) }
            Output.detail("physical size", text)
        }
        if let gamma = edid.gamma { Output.detail("gamma", String(format: "%.2f", gamma)) }
        Output.detail(
            "power management",
            [
                edid.supportsStandby ? "standby" : nil, edid.supportsSuspend ? "suspend" : nil,
                edid.supportsLowPower ? "active-off" : nil,
            ].compactMap { $0 }.joined(separator: ", ").ifEmpty("none"))
        if let limits = edid.rangeLimits { Output.detail("range limits", limits.description) }
        Output.detail("extension blocks", "\(edid.extensionBlockCount)")
        Output.detail(
            "checksums",
            edid.isValid
                ? Output.styled("all \(edid.blockChecksumsValid.count) valid", .green)
                : Output.styled(
                    "\(edid.blockChecksumsValid.filter { !$0 }.count) bad", .red))

        if !edid.detailedTimings.isEmpty {
            print("")
            Output.heading("Detailed timings")
            for (index, timing) in edid.detailedTimings.enumerated() {
                let tag = index == 0 && edid.hasPreferredTiming ? " (preferred)" : ""
                print("  \(timing.description)\(tag)")
            }
        }

        if !edid.standardTimings.isEmpty {
            print("")
            Output.heading("Standard timings")
            for timing in edid.standardTimings {
                print("  \(timing.description)  [\(timing.aspectRatio.name)]")
            }
        }

        if !edid.establishedTimings.isEmpty {
            print("")
            Output.heading("Established timings")
            print(
                "  "
                    + edid.establishedTimings.map(\.description).joined(separator: ", "))
        }
    }

    // MARK: Custom EDID

    private func apply(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let path = try arguments.require(at: 1, named: "FILE")
        let raw = try Data(contentsOf: URL(fileURLWithPath: path))

        // A display handed an EDID with a bad checksum can ignore the whole
        // blob, so fix it up rather than passing the bytes through untouched.
        let repaired = EDIDParser.fixingChecksums(raw)

        do {
            let parsed = try EDIDParser.parse(repaired)
            Output.detail("applying", "\(parsed.displayName), \(repaired.count) bytes")
            if let resolution = parsed.preferredResolution {
                Output.detail("preferred timing", "\(resolution.width)x\(resolution.height)")
            }
        } catch {
            guard arguments.flag("force") else {
                throw DisplayError.edid(
                    (error as? EDIDError) ?? .tooShort(bytes: repaired.count))
            }
            Output.warn("that blob does not parse as an EDID; applying anyway (--force)")
        }

        let handle = try AVServiceLocator.openService(for: display)
        try handle.setVirtualEDID(repaired)

        Output.success("\(display.name) is now using the EDID from \(path)")
        print("")
        print(
            Output.styled(
                "Nothing was written to the monitor. `edid revert` undoes it, and so does "
                    + "unplugging the display.", .dim))
    }

    private func revert(_ arguments: Arguments) throws {
        let display = try targetDisplay(arguments)
        let handle = try AVServiceLocator.openService(for: display)
        try handle.setVirtualEDID(nil)
        Output.success("\(display.name) is back on its real EDID")
    }

    private func json(for edid: EDID, source: EDIDReader.Source, label: String) -> [String: Any] {
        var object: [String: Any] = [
            "source": source.rawValue,
            "display": label,
            "version": "\(edid.version.major).\(edid.version.minor)",
            "manufacturerID": edid.manufacturerID,
            "productCode": edid.productCode,
            "serialNumber": edid.serialNumber,
            "yearOfManufacture": edid.yearOfManufacture,
            "digital": edid.isDigital,
            "physicalSizeMillimetres": [
                "width": edid.physicalSizeMillimetres.width,
                "height": edid.physicalSizeMillimetres.height,
            ],
            "extensionBlocks": edid.extensionBlockCount,
            "checksumsValid": edid.blockChecksumsValid,
            "bytes": edid.raw.count,
            "hex": edid.raw.map { String(format: "%02x", $0) }.joined(),
            "detailedTimings": edid.detailedTimings.map { timing in
                [
                    "width": timing.horizontalActive,
                    "height": timing.verticalActive,
                    "refreshRate": timing.refreshRate,
                    "pixelClockKHz": timing.pixelClockKHz,
                    "interlaced": timing.isInterlaced,
                ] as [String: Any]
            },
            "standardTimings": edid.standardTimings.map { timing in
                [
                    "width": timing.horizontalActive, "height": timing.verticalActive,
                    "refreshRate": timing.refreshRate, "aspectRatio": timing.aspectRatio.name,
                ] as [String: Any]
            },
        ]
        if let name = edid.monitorName { object["monitorName"] = name }
        if let text = edid.serialText { object["serialText"] = text }
        if let week = edid.weekOfManufacture { object["weekOfManufacture"] = week }
        if let depth = edid.bitDepth { object["bitDepth"] = depth }
        if let interface = edid.videoInterface { object["videoInterface"] = interface.name }
        if let gamma = edid.gamma { object["gamma"] = gamma }
        if let limits = edid.rangeLimits {
            object["rangeLimits"] = [
                "minimumVerticalHz": limits.minimumVerticalHz,
                "maximumVerticalHz": limits.maximumVerticalHz,
                "minimumHorizontalKHz": limits.minimumHorizontalKHz,
                "maximumHorizontalKHz": limits.maximumHorizontalKHz,
            ]
        }
        return object
    }

    private func hexDump(_ data: Data) -> String {
        var lines: [String] = []
        let bytes = [UInt8](data)
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let slice = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = slice.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = slice.map { $0 >= 0x20 && $0 < 0x7F ? String(UnicodeScalar($0)) : "." }
                .joined()
            lines.append(String(format: "%04x  %-47s  |%@|", offset, (hex as NSString).utf8String!, ascii))
        }
        return lines.joined(separator: "\n")
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
