import CoreGraphics
import Foundation

/// Finds displays and resolves the shorthand people type on the command line.
public enum DisplayRegistry {
    /// Maximum displays we ask CoreGraphics about. macOS itself tops out well
    /// below this.
    private static let capacity = 32

    /// Every online display: the desktop's, plus mirrored and sleeping ones.
    ///
    /// Not a display turned off with `DisplayArrangement.setEnabled(false)`.
    /// WindowServer handles turning a display off as unplugging it, so it is
    /// missing here exactly like an unplugged one; `DisplayHardware` can still
    /// tell the two apart.
    public static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: capacity)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(capacity), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Displays currently drawing a desktop.
    public static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: capacity)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(capacity), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Full information for every online display, main display first.
    public static func displays() -> [DisplayInfo] {
        onlineDisplayIDs()
            .map(DisplayInfo.init(display:))
            .sorted { lhs, rhs in
                if lhs.isMain != rhs.isMain { return lhs.isMain }
                if lhs.isBuiltin != rhs.isBuiltin { return rhs.isBuiltin }
                return lhs.id < rhs.id
            }
    }

    public static func display(id: CGDirectDisplayID) throws -> DisplayInfo {
        guard onlineDisplayIDs().contains(id) else { throw DisplayError.noSuchDisplay(id) }
        return DisplayInfo(display: id)
    }

    /// Resolve the `--display` argument.
    ///
    /// Accepts, in order: `main`, `builtin`, `external`, a 1-based index into
    /// `displays()`, a raw `CGDirectDisplayID`, a display UUID, or a
    /// case-insensitive substring of the product name. The index form is what
    /// people actually use, so it wins over a raw ID when the two could be
    /// confused -- indices are small and IDs are not.
    public static func resolve(_ selector: String) throws -> DisplayInfo {
        let all = displays()
        guard !all.isEmpty else { throw DisplayError.unsupported("no displays are online") }

        switch selector.lowercased() {
        case "main", "primary":
            if let main = all.first(where: \.isMain) { return main }
        case "builtin", "built-in", "internal":
            if let builtin = all.first(where: \.isBuiltin) { return builtin }
            throw DisplayError.unsupported("this Mac has no built-in display")
        case "external":
            let external = all.filter { !$0.isBuiltin && !$0.isVirtual }
            if external.count > 1 {
                throw DisplayError.invalidArgument(
                    "\(external.count) external displays are connected; name one explicitly")
            }
            if let only = external.first { return only }
            throw DisplayError.unsupported("no external display is connected")
        default:
            break
        }

        // A small integer is an index into the list the user just saw.
        if let index = Int(selector), index >= 1, index <= all.count {
            return all[index - 1]
        }

        if let numeric = UInt32(selector), let match = all.first(where: { $0.id == numeric }) {
            return match
        }

        if let uuid = UUID(uuidString: selector),
            let match = all.first(where: { $0.uuid == uuid })
        {
            return match
        }

        let needle = selector.lowercased()
        let byName = all.filter { $0.name.lowercased().contains(needle) }
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 {
            throw DisplayError.invalidArgument(
                "\"\(selector)\" matches \(byName.count) displays: "
                    + byName.map(\.name).joined(separator: ", "))
        }

        throw DisplayError.invalidArgument(
            "no display matches \"\(selector)\"; try an index 1...\(all.count), "
                + "\"main\", \"builtin\", \"external\", an ID, a UUID or part of the name")
    }

    /// The default target when no `--display` is given: the main display.
    public static func defaultDisplay() throws -> DisplayInfo {
        try resolve("main")
    }
}
