import Foundation

/// A tiny hand-rolled argument parser.
///
/// Deliberately dependency-free: this package builds offline with nothing but
/// the Swift toolchain, which matters for a tool whose whole job is poking at
/// the OS it runs on.
public struct Arguments {
    /// Positional arguments, in order, after the subcommand path.
    public private(set) var positional: [String] = []
    private var options: [String: String] = [:]
    private var flags: Set<String> = []

    /// Parse `--key value`, `--key=value`, `--flag` and bare positionals.
    /// Everything after a bare `--` is positional, so values that look like
    /// options can still be passed.
    public init(_ raw: [String]) {
        var iterator = raw.makeIterator()
        var onlyPositional = false

        while let token = iterator.next() {
            if onlyPositional {
                positional.append(token)
                continue
            }
            if token == "--" {
                onlyPositional = true
                continue
            }
            guard token.hasPrefix("-"), token.count > 1 else {
                positional.append(token)
                continue
            }

            let name = String(token.drop(while: { $0 == "-" }))
            if let separator = name.firstIndex(of: "=") {
                options[String(name[name.startIndex..<separator])] = String(
                    name[name.index(after: separator)...])
                continue
            }
            // A following token that is not itself an option is this option's
            // value; otherwise the token was a flag.
            if let next = Self.peek(&iterator) {
                options[name] = next
            } else {
                flags.insert(name)
            }
        }
    }

    /// Consume the next token if it is a value rather than another option.
    /// Returns `nil` and leaves the iterator alone otherwise.
    private static func peek(_ iterator: inout IndexingIterator<[String]>) -> String? {
        var copy = iterator
        guard let next = copy.next() else { return nil }
        // A negative number is a value, not an option.
        if next.hasPrefix("-"), Double(next) == nil { return nil }
        iterator = copy
        return next
    }

    public func string(_ names: String...) -> String? {
        for key in names {
            if let value = options[key] { return value }
        }
        return nil
    }

    public func flag(_ names: String...) -> Bool {
        for key in names {
            if flags.contains(key) { return true }
            // `--json=true` and `--json true` should both read as set.
            if let value = options[key] {
                return !["false", "no", "0", "off"].contains(value.lowercased())
            }
        }
        return false
    }

    public func int(_ names: String...) throws -> Int? {
        guard let name = names.first, let raw = value(for: names) else { return nil }
        guard let value = Int(raw) else {
            throw CLIError.badValue(option: name, value: raw, expected: "an integer")
        }
        return value
    }

    public func double(_ names: String...) throws -> Double? {
        guard let name = names.first, let raw = value(for: names) else { return nil }
        guard let value = Double(raw) else {
            throw CLIError.badValue(option: name, value: raw, expected: "a number")
        }
        return value
    }

    private func value(for names: [String]) -> String? {
        for key in names {
            if let value = options[key] { return value }
        }
        return nil
    }

    /// Positional argument at `index`, or a thrown error naming what was
    /// expected.
    public func require(at index: Int, named name: String) throws -> String {
        guard index < positional.count else { throw CLIError.missingArgument(name) }
        return positional[index]
    }
}

public enum CLIError: Error, CustomStringConvertible {
    case missingArgument(String)
    case badValue(option: String, value: String, expected: String)
    case unknownCommand(String)
    case usage(String)

    public var description: String {
        switch self {
        case let .missingArgument(name): return "missing required argument: \(name)"
        case let .badValue(option, value, expected):
            return "--\(option) expects \(expected), got \"\(value)\""
        case let .unknownCommand(name): return "unknown command: \(name)"
        case let .usage(message): return message
        }
    }
}
