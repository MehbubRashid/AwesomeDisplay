import Foundation

/// Terminal output helpers: aligned tables, colour when it is a TTY, and a
/// `--json` path so every command is scriptable.
enum Output {
    static let isTTY = isatty(STDOUT_FILENO) == 1

    enum Style: String {
        case reset = "\u{1B}[0m"
        case bold = "\u{1B}[1m"
        case dim = "\u{1B}[2m"
        case red = "\u{1B}[31m"
        case green = "\u{1B}[32m"
        case yellow = "\u{1B}[33m"
        case cyan = "\u{1B}[36m"
    }

    static func styled(_ text: String, _ style: Style) -> String {
        isTTY ? style.rawValue + text + Style.reset.rawValue : text
    }

    static func heading(_ text: String) {
        print(styled(text, .bold))
    }

    static func detail(_ label: String, _ value: String, labelWidth: Int = 22) {
        let padded = label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
        print("  \(styled(padded, .dim))\(value)")
    }

    static func success(_ text: String) {
        print(styled("✓", .green) + " " + text)
    }

    static func warn(_ text: String) {
        fflush(stdout)
        FileHandle.standardError.write(
            Data((styled("!", .yellow) + " " + text + "\n").utf8))
    }

    static func failure(_ text: String) {
        fflush(stdout)
        FileHandle.standardError.write(Data((styled("✗", .red) + " " + text + "\n").utf8))
    }

    /// Print a left-aligned table. The first row is treated as the header.
    static func table(_ rows: [[String]]) {
        guard let first = rows.first else { return }
        let columnCount = rows.map(\.count).max() ?? first.count
        var widths = [Int](repeating: 0, count: columnCount)
        for row in rows {
            for (index, cell) in row.enumerated() {
                widths[index] = max(widths[index], displayWidth(cell))
            }
        }

        for (rowIndex, row) in rows.enumerated() {
            var line = ""
            for (index, cell) in row.enumerated() {
                let pad = widths[index] - displayWidth(cell)
                line += cell + String(repeating: " ", count: max(0, pad))
                if index < row.count - 1 { line += "  " }
            }
            let trimmed = line.replacingOccurrences(
                of: "\\s+$", with: "", options: .regularExpression)
            print(rowIndex == 0 ? styled(trimmed, .bold) : trimmed)
        }
    }

    /// Character count ignoring ANSI escapes, so styled cells still align.
    private static func displayWidth(_ text: String) -> Int {
        text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression
        ).count
    }

    static func json(_ value: Any) {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ),
            let text = String(data: data, encoding: .utf8)
        else {
            failure("could not encode JSON output")
            return
        }
        print(text)
    }
}
