import AwesomeDisplayCore
import Foundation

/// `awesomedisplay brightness` -- one brightness control for every display.
struct BrightnessCommand: Command {
    static let name = "brightness"
    static let summary = "Read or set brightness on any display"
    static let usage = """
        awesomedisplay brightness [--display <sel>] [--all] [--json]
            Show brightness and which mechanism each display uses.

        awesomedisplay brightness <VALUE> [--display <sel>] [--all]
            Set brightness. VALUE is 0-100, 0.0-1.0, a percentage (60%),
            or a relative step (+10, -10).

        Options:
          --hardware-only   fail instead of falling back to gamma dimming
          --osd             show the system brightness HUD on the display

        Gamma dimming only lasts while the setting process runs, so a one-shot
        `brightness` on a gamma-only display will not stick -- `color dim`
        holds it open instead.

        Mechanisms, in the order they are tried:
          DisplayServices   built-in and Apple displays; real backlight
          DDC/CI            third-party monitors over I2C; real backlight
          gamma             software dimming; costs colour depth, works anywhere
        """

    func run(_ arguments: Arguments) throws {
        let value = arguments.positional.first
        let displays = try targetDisplays(arguments)
        let allowGamma = !arguments.flag("hardware-only")

        guard let value else {
            try report(displays, allowGamma: allowGamma, json: arguments.flag("json"))
            return
        }

        for display in displays {
            let controller = try BrightnessController.open(for: display, allowGamma: allowGamma)
            let target = try resolve(value, using: controller)
            try controller.setBrightness(target)

            if arguments.flag("osd") {
                NativeOSD.show(.brightness, on: display.id, value: target)
            }

            let suffix = controller.mechanism.isHardware ? "" : " (software dimming)"
            Output.success(
                String(
                    format: "%@ brightness %.0f%%%@", display.name, target * 100, suffix))

            if !controller.mechanism.isHardware {
                Output.warn(
                    "that was a gamma change, which macOS undoes when this process exits. "
                        + "Use `color dim` to hold it, or a display with DDC/CI for a "
                        + "setting that sticks.")
            }
        }
    }

    private func report(_ displays: [DisplayInfo], allowGamma: Bool, json: Bool) throws {
        var rows: [[String]] = [["DISPLAY", "BRIGHTNESS", "MECHANISM", "NOTE"]]
        var objects: [[String: Any]] = []

        for display in displays {
            guard let controller = try? BrightnessController.open(
                for: display, allowGamma: allowGamma)
            else {
                rows.append([display.name, "—", "none", "no brightness control available"])
                objects.append([
                    "display": display.name, "id": display.id, "available": false,
                ])
                continue
            }

            let level = try? controller.brightness()
            let text = level.flatMap { $0 }.map { String(format: "%.0f%%", $0 * 100) } ?? "—"
            var note = ""
            if !controller.mechanism.isHardware {
                note = "not backlight: scales the gamma table"
            } else if !controller.mechanism.canReadBack {
                note =
                    level.flatMap { $0 } == nil
                    ? "set a value to sync; this display cannot report its own"
                    : "remembered here; this display cannot report its own"
            }

            rows.append([
                display.name, text,
                controller.mechanism.isHardware
                    ? Output.styled(controller.mechanism.rawValue, .green)
                    : Output.styled(controller.mechanism.rawValue, .yellow),
                note,
            ])
            objects.append([
                "display": display.name,
                "id": display.id,
                "available": true,
                "brightness": level.flatMap { $0 } ?? -1,
                "mechanism": controller.mechanism.rawValue,
                "hardware": controller.mechanism.isHardware,
            ])
        }

        if json {
            Output.json(objects)
        } else {
            Output.table(rows)
        }
    }

    /// Accept `60`, `0.6`, `60%`, `+10` and `-10`.
    private func resolve(_ raw: String, using controller: BrightnessController) throws -> Double {
        if raw.hasPrefix("+") || raw.hasPrefix("-") {
            guard let step = Double(raw) else {
                throw CLIError.badValue(
                    option: "value", value: raw, expected: "a relative step such as +10 or -5")
            }
            let current = try controller.brightness() ?? 1
            // A bare +10 means ten percentage points, not ten per cent of the
            // current value, which is what the keyboard keys do.
            let delta = abs(step) > 1 ? step / 100 : step
            return min(max(current + delta, 0), 1)
        }

        let text = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
        guard let number = Double(text) else {
            throw CLIError.badValue(
                option: "value", value: raw, expected: "0-100, 0.0-1.0, a percentage, or +/-N")
        }
        // 0.0...1.0 is a fraction; anything above 1 is a percentage. The
        // ambiguity at exactly 1 resolves to 100%, which is what someone
        // typing "1" after "0.5" almost certainly means is full brightness.
        let fraction = raw.hasSuffix("%") || number > 1 ? number / 100 : number
        guard (0...1).contains(fraction) else {
            throw CLIError.badValue(
                option: "value", value: raw, expected: "a brightness between 0 and 100")
        }
        return fraction
    }
}
