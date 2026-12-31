import AppKit
import Foundation

/// A scratchpad window position saved for one monitor in one screen setup.
struct SavedScratchpadPosition: Codable, Equatable, Sendable {
    let topLeft: Point
    let width: CGFloat
    let height: CGFloat
    let monitorTopLeft: Point
    let monitorWidth: CGFloat
    let monitorHeight: CGFloat
    let updatedAt: Date

    var rect: Rect {
        Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: width, height: height)
    }
}

/// Durable per-app scratchpad position memory, keyed by the whole monitor set
/// (setupKey) -> bundle id -> monitor -> position. Fallback only: the per-window
/// positions live in memory, this file survives reboots.
final class ScratchpadStore {
    @MainActor static var shared = ScratchpadStore()

    /// setupKey -> bundle id -> monitor key ("<x>,<y>") -> position
    private var data: [String: [String: [String: SavedScratchpadPosition]]] = [:]
    let storageURL: URL
    /// While true, `remember` updates in-memory data but defers the JSON write until `flush()`.
    /// Move capture coalesces its per-window updates into a single write with this.
    var isSaveDeferred = false
    private var hasPendingSave = false

    private static var defaultURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("AeroSpace/scratchpad.json")
    }

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? Self.defaultURL
        load()
    }

    static func setupKey(monitors: [MonitorInfo]) -> String {
        MonitorProfile(monitors).key
    }

    func remember(_ rect: Rect, bundleId: String, monitor: MonitorInfo, setupKey: String) {
        let monitorRect = monitor.rect
        let position = SavedScratchpadPosition(
            topLeft: rect.topLeftCorner,
            width: rect.width,
            height: rect.height,
            monitorTopLeft: monitorRect.topLeftCorner,
            monitorWidth: monitorRect.width,
            monitorHeight: monitorRect.height,
            updatedAt: Date(),
        )
        data[setupKey, default: [:]][bundleId, default: [:]][Self.monitorKey(monitorRect.topLeftCorner)] = position
        if isSaveDeferred {
            hasPendingSave = true
        } else {
            save()
        }
    }

    /// Writes any deferred in-memory updates to disk. No-op when nothing is pending.
    func flush() {
        guard hasPendingSave else { return }
        hasPendingSave = false
        save()
    }

    func saved(bundleId: String, setupKey: String, monitorTopLeft: Point) -> SavedScratchpadPosition? {
        data[setupKey]?[bundleId]?[Self.monitorKey(monitorTopLeft)]
    }

    /// The position to fall back to when nothing is saved for the requested monitor in the
    /// requested setup: the most recently updated entry for the bundle on another monitor in the
    /// same setup, else the most recently updated entry from any other setup. The same-setup
    /// branch never returns the entry saved on `excludingMonitorTopLeft` itself. Entries from
    /// other setups are not filtered by monitor: a single-display setup has its primary monitor
    /// at (0,0), the same top-left as the focused monitor, and its position is exactly what has
    /// to be carried over.
    func fallback(bundleId: String, setupKey: String, excludingMonitorTopLeft: Point) -> SavedScratchpadPosition? {
        let excludedKey = Self.monitorKey(excludingMonitorTopLeft)
        let sameSetup = (data[setupKey]?[bundleId] ?? [:])
            .filter { $0.key != excludedKey }
            .map(\.value)
        if let position = Self.mostRecent(sameSetup) {
            return position
        }
        var otherSetups: [SavedScratchpadPosition] = []
        for (key, bundles) in data where key != setupKey {
            guard let entries = bundles[bundleId] else { continue }
            for (_, position) in entries {
                otherSetups.append(position)
            }
        }
        return Self.mostRecent(otherSetups)
    }

    private static func monitorKey(_ topLeft: Point) -> String {
        "\(topLeft.x),\(topLeft.y)"
    }

    private static func mostRecent(_ positions: [SavedScratchpadPosition]) -> SavedScratchpadPosition? {
        positions.max { a, b in
            (a.updatedAt, a.monitorTopLeft.x, a.monitorTopLeft.y) < (b.updatedAt, b.monitorTopLeft.x, b.monitorTopLeft.y)
        }
    }

    private func load() {
        guard let raw = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([String: [String: [String: SavedScratchpadPosition]]].self, from: raw)
        else {
            data = [:]
            return
        }
        data = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let raw = try? encoder.encode(data) else { return }
        try? FileManager.default.createDirectory(
            at: storageURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try? raw.write(to: storageURL)
    }
}
