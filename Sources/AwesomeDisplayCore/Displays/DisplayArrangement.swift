import CoreGraphics
import Foundation

/// Saving and restoring the display arrangement.
///
/// macOS forgets where displays were whenever one sleeps, is unplugged, or a
/// dock renegotiates -- windows pile onto one screen and the layout has to be
/// dragged back. Capturing the arrangement and reapplying it is the fix, and
/// it is why this exists as a first-class feature rather than a setting.
public enum DisplayArrangement {
    /// One display's place in the layout.
    public struct Placement: Codable, Sendable, Equatable {
        /// Matched on reconnect. Display IDs are reassigned, UUIDs are not.
        public let uuid: String?
        public let vendorID: UInt32
        public let productID: UInt32
        public let serialNumber: UInt32
        public let name: String

        public let originX: Int
        public let originY: Int
        public let isMain: Bool
        /// UUID of the display this one mirrors, if any.
        public let mirrorsUUID: String?

        public init(_ display: DisplayInfo, mirrorsUUID: String?) {
            self.uuid = display.uuid?.uuidString
            self.vendorID = display.vendorID
            self.productID = display.productID
            self.serialNumber = display.serialNumber
            self.name = display.name
            self.originX = Int(display.bounds.origin.x)
            self.originY = Int(display.bounds.origin.y)
            self.isMain = display.isMain
            self.mirrorsUUID = mirrorsUUID
        }

        /// Whether this placement describes `display`.
        func matches(_ display: DisplayInfo) -> Bool {
            if let uuid, let other = display.uuid?.uuidString { return uuid == other }
            return vendorID == display.vendorID && productID == display.productID
                && serialNumber == display.serialNumber
        }
    }

    public struct Snapshot: Codable, Sendable {
        public let capturedAt: Date
        public let placements: [Placement]

        public var description: String {
            placements.map { placement in
                "\(placement.name) at (\(placement.originX), \(placement.originY))"
                    + (placement.isMain ? " [main]" : "")
            }.joined(separator: ", ")
        }
    }

    /// Capture where every display currently sits.
    public static func capture() -> Snapshot {
        let displays = DisplayRegistry.displays()
        let uuidByID = Dictionary(
            uniqueKeysWithValues: displays.map { ($0.id, $0.uuid?.uuidString) })

        return Snapshot(
            capturedAt: Date(),
            placements: displays.map { display in
                Placement(
                    display, mirrorsUUID: display.mirrorsDisplay.flatMap { uuidByID[$0] ?? nil })
            })
    }

    /// Put the displays back where the snapshot says they were.
    ///
    /// Displays the snapshot does not mention are left alone, and placements
    /// with no matching display are skipped -- restoring a layout onto a
    /// different set of monitors should move what it can, not fail.
    ///
    /// - Returns: how many displays were moved.
    @discardableResult
    public static func restore(_ snapshot: Snapshot) throws -> Int {
        let displays = DisplayRegistry.displays()
        guard !displays.isEmpty else { return 0 }

        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            throw DisplayError.apiFailure(
                call: "CGBeginDisplayConfiguration", status: begin.rawValue)
        }

        var moved = 0
        do {
            // The main display has to be at the origin, so place it first and
            // let everything else be positioned relative to it.
            let ordered = snapshot.placements.sorted { $0.isMain && !$1.isMain }

            for placement in ordered {
                guard let display = displays.first(where: { placement.matches($0) }) else {
                    continue
                }
                let status = CGConfigureDisplayOrigin(
                    configuration, display.id, Int32(placement.originX),
                    Int32(placement.originY))
                guard status == .success else {
                    throw DisplayError.apiFailure(
                        call: "CGConfigureDisplayOrigin", status: status.rawValue)
                }
                moved += 1
            }
        } catch {
            CGCancelDisplayConfiguration(configuration)
            throw error
        }

        let complete = CGCompleteDisplayConfiguration(configuration, .permanently)
        guard complete == .success else {
            throw DisplayError.apiFailure(
                call: "CGCompleteDisplayConfiguration", status: complete.rawValue)
        }
        return moved
    }

    // MARK: Persistence

    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("awesomedisplay/arrangements.json")
    }

    public static func save(_ snapshot: Snapshot, named name: String, to url: URL? = nil) throws {
        let url = url ?? defaultStorageURL
        var saved = (try? load(from: url)) ?? [:]
        saved[name] = snapshot

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(saved).write(to: url)
    }

    public static func load(from url: URL? = nil) throws -> [String: Snapshot] {
        let url = url ?? defaultStorageURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([String: Snapshot].self, from: Data(contentsOf: url))
    }

    // MARK: Enabling displays

    /// Turn a display off without unplugging it. It stays connected but leaves
    /// the desktop, and its windows move elsewhere.
    ///
    /// To CoreGraphics a display that is off looks unplugged: it drops out of
    /// `DisplayRegistry.onlineDisplayIDs()` and `CGDisplayIsOnline` reads
    /// false. Keep its ID to turn it back on, and ask `DisplayHardware`
    /// whether it is still attached.
    ///
    /// Being off also outlasts an unplug. Turning on a display that is not
    /// plugged in is ignored, yet the display stays off under the same ID:
    /// plugged back in, it gets no picture until it is turned on again.
    /// `DisplayHardware.LeftOff` keeps track of those.
    ///
    /// `option` defaults to `.forSession`, which is right for a person typing a
    /// command. Pass `.forAppOnly` when the change should not outlive the
    /// calling process: if it quits or crashes, macOS turns the display back
    /// on by itself, so a dark monitor can never be left behind.
    public static func setEnabled(
        _ enabled: Bool, for display: CGDirectDisplayID,
        option: CGConfigureOption = .forSession
    ) throws {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            throw DisplayError.apiFailure(
                call: "CGBeginDisplayConfiguration", status: begin.rawValue)
        }
        do {
            try SkyLight.configure(configuration, display: display, enabled: enabled)
        } catch {
            CGCancelDisplayConfiguration(configuration)
            throw error
        }
        // Never permanent: a display that does not come back should be back
        // after a logout (or, with `.forAppOnly`, when the caller exits).
        let complete = CGCompleteDisplayConfiguration(configuration, option)
        guard complete == .success else {
            throw DisplayError.apiFailure(
                call: "CGCompleteDisplayConfiguration", status: complete.rawValue)
        }
    }

    /// Mirror `display` onto `source`, or pass `nil` to stop mirroring.
    public static func setMirror(
        of source: CGDirectDisplayID?, for display: CGDirectDisplayID
    ) throws {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            throw DisplayError.apiFailure(
                call: "CGBeginDisplayConfiguration", status: begin.rawValue)
        }
        let status = CGConfigureDisplayMirrorOfDisplay(
            configuration, display, source ?? kCGNullDirectDisplay)
        guard status == .success else {
            CGCancelDisplayConfiguration(configuration)
            throw DisplayError.apiFailure(
                call: "CGConfigureDisplayMirrorOfDisplay", status: status.rawValue)
        }
        let complete = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard complete == .success else {
            throw DisplayError.apiFailure(
                call: "CGCompleteDisplayConfiguration", status: complete.rawValue)
        }
    }
}
