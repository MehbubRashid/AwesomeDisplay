import Foundation

/// A monitor's MCCS capability string, parsed.
///
/// The raw form is a nested parenthesised list, e.g.
/// `(prot(monitor)type(LCD)model(34WQ75)cmds(01 02 03 0C E3 F3)vcp(02 04 10 12
/// 60(0F 11 1B) …)mccs_ver(2.1))`. It is the only honest way to know which
/// controls a display implements -- probing each code is slow and some panels
/// answer "supported" for controls that do nothing.
///
/// Parsing is a pure function over a string, so it is fully unit-testable
/// against capability strings captured from real hardware.
public struct MCCSCapabilities: Sendable, Equatable {
    /// The string exactly as the monitor sent it.
    public let raw: String

    public let protocolClass: String?
    public let type: String?
    public let model: String?
    public let mccsVersion: String?
    /// Opcodes the monitor says it accepts (the `cmds` list).
    public let commands: Set<UInt8>
    /// VCP codes, each with its enumerated values where the monitor lists them.
    public let vcpCodes: [UInt8: [UInt16]]
    /// Top-level keys we recognised but do not interpret, kept so `--json`
    /// output is not lossy.
    public let other: [String: String]

    public func supports(_ vcp: VCP) -> Bool { vcpCodes[vcp.code] != nil }
    public func supports(code: UInt8) -> Bool { vcpCodes[code] != nil }

    /// Values a enumerated control accepts, e.g. the inputs on VCP 0x60.
    public func values(for code: UInt8) -> [UInt16] { vcpCodes[code] ?? [] }

    /// Input sources this monitor lists, in the order it listed them.
    public var inputSources: [InputSource] {
        values(for: VCP.inputSource.code).compactMap(InputSource.init(rawValue:))
    }

    /// Named controls this monitor implements.
    public var knownControls: [VCP] {
        VCP.known.filter { vcpCodes[$0.code] != nil }
    }

    /// Codes the monitor lists that we have no name for.
    public var unknownControlCodes: [UInt8] {
        let named = Set(VCP.known.map(\.code))
        return vcpCodes.keys.filter { !named.contains($0) }.sorted()
    }

    // MARK: Parsing

    /// Parse a capability string. Never throws: a monitor with a mangled
    /// string should degrade to "we know less about it", not to an error, and
    /// `isEmpty` reports whether anything was understood.
    public static func parse(_ raw: String) -> MCCSCapabilities {
        let sections = topLevelSections(of: unwrapped(raw))

        var commands: Set<UInt8> = []
        if let text = sections["cmds"] {
            commands = Set(text.split(whereSeparator: \.isWhitespace).compactMap {
                UInt8($0, radix: 16)
            })
        }

        var vcpCodes: [UInt8: [UInt16]] = [:]
        if let text = sections["vcp"] { vcpCodes = parseVCPList(text) }

        var other: [String: String] = [:]
        let interpreted: Set<String> = ["prot", "type", "model", "cmds", "vcp", "mccs_ver"]
        for (key, value) in sections where !interpreted.contains(key) {
            other[key] = value
        }

        return MCCSCapabilities(
            raw: raw,
            protocolClass: sections["prot"],
            type: sections["type"],
            model: sections["model"],
            mccsVersion: sections["mccs_ver"],
            commands: commands,
            vcpCodes: vcpCodes,
            other: other)
    }

    public var isEmpty: Bool { vcpCodes.isEmpty && commands.isEmpty }

    /// Strip the parentheses wrapping the whole string.
    ///
    /// A complete string is `(…)`, but a monitor that stops answering partway
    /// through sends an opening parenthesis with no closing one. Leaving that
    /// in makes the entire remainder look like the value of an empty key, so
    /// a truncated string would parse as nothing at all rather than as the
    /// part that did arrive.
    private static func unwrapped(_ raw: String) -> String {
        var body = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard body.hasPrefix("(") else { return String(body) }
        body = body.dropFirst()
        // Only drop a trailing ")" if it is the one that matched: on a
        // truncated string the final ")" belongs to an inner section.
        if body.hasSuffix(")"),
            body.filter({ $0 == "(" }).count == body.filter({ $0 == ")" }).count - 1
        {
            body = body.dropLast()
        }
        return String(body)
    }

    /// Split `key(value)key(value)…` at the top level, respecting nesting.
    private static func topLevelSections(of body: String) -> [String: String] {
        var sections: [String: String] = [:]
        var key = ""
        var value = ""
        var depth = 0

        for character in body {
            switch character {
            case "(":
                depth += 1
                // The outermost "(" opens a value; deeper ones belong to it.
                if depth > 1 { value.append(character) }
            case ")":
                depth -= 1
                if depth > 0 {
                    value.append(character)
                } else if depth == 0 {
                    let name = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !name.isEmpty { sections[name] = value }
                    key = ""
                    value = ""
                } else {
                    // Unbalanced ")" -- a truncated string. Stop cleanly.
                    return sections
                }
            default:
                if depth == 0 { key.append(character) } else { value.append(character) }
            }
        }
        return sections
    }

    /// Parse the `vcp(...)` body: hex codes, each optionally followed by a
    /// parenthesised list of the values it accepts.
    private static func parseVCPList(_ text: String) -> [UInt8: [UInt16]] {
        var result: [UInt8: [UInt16]] = [:]
        var token = ""
        var pendingCode: UInt8?
        var values = ""
        var depth = 0

        func flush() {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            token = ""
            guard !trimmed.isEmpty, let code = UInt8(trimmed, radix: 16) else { return }
            if let previous = pendingCode, result[previous] == nil { result[previous] = [] }
            pendingCode = code
            result[code] = []
        }

        for character in text {
            if depth > 0 {
                if character == ")" {
                    depth -= 1
                    if depth == 0 {
                        if let code = pendingCode {
                            result[code] = values.split(whereSeparator: \.isWhitespace)
                                .compactMap { UInt16($0, radix: 16) }
                        }
                        values = ""
                        pendingCode = nil
                    } else {
                        values.append(character)
                    }
                } else {
                    if character == "(" { depth += 1 }
                    values.append(character)
                }
                continue
            }

            switch character {
            case "(":
                // The token just before "(" is the code these values belong to.
                flush()
                depth = 1
            case let c where c.isWhitespace:
                flush()
            default:
                token.append(character)
            }
        }
        flush()
        return result
    }
}
