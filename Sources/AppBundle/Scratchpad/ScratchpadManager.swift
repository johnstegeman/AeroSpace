import Common
import Foundation

enum ScratchpadOrigin: String, Sendable {
    case hotkey, cli, dock, toggle, summon
}

func scratchpadTelemetryPayload(appBundleId: String?, windowId: OpaqueWindowId, origin: ScratchpadOrigin) -> [String: TelemetryValue] {
    var payload: [String: TelemetryValue] = [
        "windowId": .int(Int(windowId.rawId)),
        "origin": .string(origin.rawValue),
    ]
    if let appBundleId {
        payload["appBundleId"] = .string(appBundleId)
    }
    return payload
}

/// Scratchpad membership and per-window position model. Hidden windows live in the single global
/// `macosScratchpadWindowsContainer` and are never part of any workspace.
@MainActor
final class ScratchpadManager {
    static var shared = ScratchpadManager()

    var store: ScratchpadStore
    var hiddenWindowIds: Set<OpaqueWindowId> = []
    var explicitMemberIds: Set<OpaqueWindowId> = []
    var excludedWindowIds: Set<OpaqueWindowId> = []
    var windowPositions: [OpaqueWindowId: [String: Rect]] = [:]

    init(store: ScratchpadStore = .shared) {
        self.store = store
    }

    func resetForTests() {
        hiddenWindowIds = []
        explicitMemberIds = []
        excludedWindowIds = []
        windowPositions = [:]
    }

    func isHidden(_ window: Window) -> Bool {
        hiddenWindowIds.contains(window.windowId) || window.parent === macosScratchpadWindowsContainer
    }

    func isListedApp(_ bundleId: String?) -> Bool {
        guard let bundleId else { return false }
        return config.scratchpad.appIds.contains(bundleId)
    }

    func isMember(_ window: Window) -> Bool {
        if excludedWindowIds.contains(window.windowId) { return false }
        guard window.isFloating || isHidden(window) else { return false }
        return isListedApp(window.app.rawAppBundleId) || explicitMemberIds.contains(window.windowId)
    }

    func actableMembers(forApp bundleId: String) -> [Window] {
        appWindows(bundleId: bundleId)
            .filter(isMember)
            .sorted { $0.windowId.rawId < $1.windowId.rawId }
    }

    func appWindows(bundleId: String) -> [Window] {
        allKnownWindows().filter { $0.app.rawAppBundleId == bundleId }
    }

    func listLines() -> [String] {
        allKnownWindows()
            .filter(isMember)
            .map { window in
                "\(window.app.rawAppBundleId ?? "") \(window.windowId.rawId) \(isHidden(window) ? "hidden" : "shown")"
            }
            .sorted()
    }

    private func allKnownWindows() -> [Window] {
        if isUnitTest {
            Workspace.all.flatMap(\.allLeafWindowsRecursive) +
                macosScratchpadWindowsContainer.children.filterIsInstance(of: Window.self)
        } else {
            MacWindow.allWindows.map { $0 as Window }
        }
    }
}
