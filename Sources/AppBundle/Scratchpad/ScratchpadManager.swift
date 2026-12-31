import AppKit
import Common
import Foundation

enum ScratchpadOrigin: String, Sendable {
    case hotkey, cli, dock, toggle, summon
}

func scratchpadTelemetryPayload(appBundleId: String?, windowId: OpaqueWindowId, origin: ScratchpadOrigin) -> [String: TelemetryValue] {
    [
        "appBundleId": .string(appBundleId ?? ""),
        "windowId": .int(Int(windowId.rawId)),
        "origin": .string(origin.rawValue),
    ]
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
    /// Most recently shown or focused member windows, most recent first.
    var memberFocusRecency: [OpaqueWindowId] = []
    /// Test hook for the Finder fallback. When nil, the real Finder is activated outside unit tests.
    var activateFinderForTests: (() -> Void)? = nil
    /// When the most recent window was closed. Time-based, not cleared per refresh session, so a
    /// cancelled refresh cannot lose the close suppression.
    var lastWindowClosedAt: Date? = nil
    /// Any-window close suppresses scratchpad summon on close-induced native activation for this long.
    var closeSuppressionInterval: TimeInterval = 0.5
    /// Last AX rect observed by user-move capture for each window. AeroSpace-owned frame writes
    /// (`setAxFrame`) invalidate a window's baseline so the next capture only re-baselines.
    var lastObservedRects: [OpaqueWindowId: Rect] = [:]
    /// The setup key whose setup change has been handled. nil until the first complete refresh.
    var lastSetupKey: String? = nil

    init(store: ScratchpadStore = .shared) {
        self.store = store
    }

    func resetForTests() {
        hiddenWindowIds = []
        explicitMemberIds = []
        excludedWindowIds = []
        windowPositions = [:]
        memberFocusRecency = []
        lastWindowClosedAt = nil
        lastObservedRects = [:]
        lastSetupKey = nil
    }

    func isHidden(_ window: Window) -> Bool {
        hiddenWindowIds.contains(window.windowId) || window.parent === macosScratchpadWindowsContainer
    }

    /// True when the window is really on screen where its AX rect is a position: not scratchpad-hidden,
    /// not parked at the hideInCorner corner, and on a visible workspace. Otherwise the AX rect is park garbage.
    private func hasReliableOnScreenRect(_ window: Window) -> Bool {
        !isHidden(window) && !window.isHiddenInCorner && window.nodeWorkspace?.isVisible == true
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

    /// The lowest-id window of an app that is really on screen on a workspace (not minimized,
    /// popup, hidden-app or scratchpad-hidden). Deterministic: dictionary order is not.
    private func firstVisibleWorkspaceWindow(forApp bundleId: String) -> Window? {
        appWindows(bundleId: bundleId)
            .filter { !isHidden($0) && ($0.parent is TilingContainer || $0.parent is FloatingWindowsContainer) }
            .sorted { $0.windowId.rawId < $1.windowId.rawId }
            .first
    }

    func listLines() -> [String] {
        allKnownWindows()
            .filter(isMember)
            .map { window in
                "\(window.app.rawAppBundleId ?? "") \(window.windowId.rawId) \(isHidden(window) ? "hidden" : "shown")"
            }
            .sorted()
    }

    // MARK: - Hidden window lifecycle

    func currentSetupKey() -> String {
        ScratchpadStore.setupKey(monitors: globalSortedMonitorInfos)
    }

    func resolvedOrigin(_ env: CmdEnv) -> ScratchpadOrigin {
        env.commandSource == .cli ? .cli : .hotkey
    }

    /// Binds a floating member window into the global hidden container, remembers its rect and
    /// parks it at the hideInCorner corner position. Returns false (no-op) for tiled or already
    /// hidden windows.
    @discardableResult
    func hideMember(_ window: Window, origin: ScratchpadOrigin, event: String, moveFocus: Bool = true) async -> Bool {
        if !window.isFloating || isHidden(window) { return false }
        let wasFocused = globalFocus.windowOrNil?.windowId == window.windowId
        // layoutWorkspaces() parks windows of an invisible workspace at the hideInCorner corner.
        // That parking rect is not the window's position: never remember it.
        let parked = window.isHiddenInCorner || window.nodeWorkspace?.isVisible != true
        let rect: Rect? = if parked {
            nil
        } else {
            try? await window.getAxRect(.cancellable)
        }
        let monitor: MonitorInfo = rect?.center.monitorApproximation ?? globalFocus.workspace.workspaceMonitorInfo
        let setupKey = currentSetupKey()
        if let rect {
            windowPositions[window.windowId, default: [:]][setupKey] = rect
            window.lastFloatingSize = rect.size
            if let bundleId = window.app.rawAppBundleId {
                store.remember(
                    rect,
                    bundleId: bundleId,
                    monitor: monitor,
                    setupKey: setupKey,
                )
            }
        }
        if parked {
            window.clearHiddenInCornerStateWithoutApplyingFrame()
        }
        window.bind(to: macosScratchpadWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        hiddenWindowIds.insert(window.windowId)
        // The hidden container has no nodeMonitorInfo, so layout/hideInCorner will not park it
        parkHiddenWindow(window, on: monitor, monitors: globalSortedMonitorInfos, size: rect?.size ?? window.lastFloatingSize)
        telemetryLog(event, payload: scratchpadTelemetryPayload(
            appBundleId: window.app.rawAppBundleId,
            windowId: window.windowId,
            origin: origin,
        ))
        if wasFocused && moveFocus {
            focusNonScratchpadWindow()
        }
        return true
    }

    /// `scratchpad move`: clears any exclusion, records the window as an explicit member and hides it.
    /// Guard-first: a tiled or already hidden window is left untouched (no membership mutation).
    @discardableResult
    func moveToScratchpad(_ window: Window, origin: ScratchpadOrigin, event: String = "scratchpad.moved") async -> Bool {
        guard window.isFloating, !isHidden(window) else { return false }
        excludedWindowIds.remove(window.windowId)
        explicitMemberIds.insert(window.windowId)
        return await hideMember(window, origin: origin, event: event)
    }

    /// The corner where a hidden window can be parked while overlapping the fewest monitors.
    /// Shared with `layoutWorkspaces()` so both pick the same side, including multi-monitor setups.
    func optimalHideCorner(for monitor: MonitorInfo, monitors: [MonitorInfo]) -> OptimalHideCorner {
        let xOff = monitor.width * 0.1
        let yOff = monitor.height * 0.1
        // brc = bottomRightCorner
        let brc1 = monitor.rect.bottomRightCorner + Point(x: 2, y: -yOff)
        let brc2 = monitor.rect.bottomRightCorner + Point(x: -xOff, y: 2)
        let brc3 = monitor.rect.bottomRightCorner + Point(x: 2, y: 2)

        // blc = bottomLeftCorner
        let blc1 = monitor.rect.bottomLeftCorner + Point(x: -2, y: -yOff)
        let blc2 = monitor.rect.bottomLeftCorner + Point(x: xOff, y: 2)
        let blc3 = monitor.rect.bottomLeftCorner + Point(x: -2, y: 2)

        func contains(_ monitor: MonitorInfo, _ point: Point) -> Int { monitor.rect.contains(point) ? 1 : 0 }
        let important = 10

        return monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
            monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
            ? .bottomLeftCorner
            : .bottomRightCorner
    }

    /// Top-left position for a parked hidden window, reusing `MacWindow.hideInCorner`'s corner math.
    func parkOrigin(for window: Window, monitor: MonitorInfo, monitors: [MonitorInfo], size: CGSize) -> Point {
        switch optimalHideCorner(for: monitor, monitors: monitors) {
            case .bottomLeftCorner:
                let onePixelOffset: Point = isZoomApp(window) ? .zero : Point(x: 1, y: -1)
                return monitor.visibleRect.bottomLeftCorner + onePixelOffset + Point(x: -size.width, y: 0)
            case .bottomRightCorner:
                let onePixelOffset: Point = isZoomApp(window) ? .zero : Point(x: 1, y: 1)
                return monitor.visibleRect.bottomRightCorner - onePixelOffset
        }
    }

    func parkHiddenWindow(_ window: Window, on monitor: MonitorInfo, monitors: [MonitorInfo], size: CGSize?) {
        // Always park: fall back to lastFloatingSize, then to the monitor's visible size.
        let size = size ?? window.lastFloatingSize ?? monitor.visibleRect.size
        window.setAxFrame(parkOrigin(for: window, monitor: monitor, monitors: monitors, size: size), size)
    }

    /// Restores a window from parking: clamps the rect into the monitor and applies it.
    /// Used by show, restore, setup change and enable.
    @discardableResult
    func unparkWindow(_ window: Window, to rect: Rect, on monitor: MonitorInfo) -> Rect {
        let (topLeft, size) = clampFloatingWindowRect(rect, into: monitor.visibleRect)
        window.setAxFrame(topLeft, size)
        return Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height)
    }

    /// Moves focus to the most recent non-hidden window of the focused workspace, or activates
    /// Finder when there is nothing focusable. Never writes `lastKnownNativeFocusedWindowId`:
    /// leaving it as the hidden window id means a lagging native focus is not a "change", and
    /// `updateFocusCache` records the new window (or nil) once macOS actually switches.
    func focusNonScratchpadWindow() {
        if let candidate = globalFocus.workspace.mostRecentWindowRecursive?.takeIf({ !isHidden($0) }),
           candidate.focusWindow()
        {
            candidate.nativeFocus()
        } else if let activateFinderForTests {
            activateFinderForTests()
        } else if !isUnitTest {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        }
    }

    // MARK: - User move capture and monitor setup changes

    /// Drops the observed AX rect baseline for a window. Called by every AeroSpace-owned frame write
    /// (`setAxFrame`), so parking, clamping, showing and layout are never recorded as user moves.
    func invalidateBaseline(for id: OpaqueWindowId) {
        lastObservedRects.removeValue(forKey: id)
    }

    /// Records a user-originated move/resize: per-window position for the current setup and the
    /// durable per-app fallback.
    func recordUserMove(of window: Window, rect: Rect) {
        let setupKey = currentSetupKey()
        let monitor: MonitorInfo = rect.center.monitorApproximation
        windowPositions[window.windowId, default: [:]][setupKey] = rect
        if let bundleId = window.app.rawAppBundleId {
            store.remember(
                rect,
                bundleId: bundleId,
                monitor: monitor,
                setupKey: setupKey,
            )
        }
    }

    /// Records a user-originated frame change (mouse manipulation end, explicit move/resize command)
    /// when the window is an act-able visible member on a visible workspace.
    func recordUserFrameChangeIfMember(_ window: Window) async {
        guard isMember(window), !isHidden(window),
              window.nodeWorkspace?.isVisible == true,
              !window.isHiddenInCorner,
              let rect = try? await window.getAxRect(.cancellable)
        else { return }
        recordUserMove(of: window, rect: rect)
        lastObservedRects[window.windowId] = rect
    }

    /// Detects user drags/resizes by comparing the current AX rect against the last observed one.
    /// Skipped while the monitor setup changed but has not been handled yet (setup goes first).
    /// Only members on a visible workspace and not hidden in a corner are considered.
    func captureUserMoves_nonCancellable() async {
        guard lastSetupKey == currentSetupKey() else { return }
        // Coalesce the per-window store writes of this pass into a single JSON write. Reentrant: a
        // concurrent nested capture restores the outer deferral and only the outer pass flushes.
        let wasSaveDeferred = store.isSaveDeferred
        store.isSaveDeferred = true
        defer {
            store.isSaveDeferred = wasSaveDeferred
            if !wasSaveDeferred { store.flush() }
        }
        for window in allKnownWindows() {
            let eligible = isMember(window) && !isHidden(window) &&
                window.nodeWorkspace?.isVisible == true && !window.isHiddenInCorner
            guard eligible else {
                // Never keep a stale baseline for a skipped window. AeroSpace-owned frame writes on
                // the way back in (hideInCorner, layout, unpark) also invalidate it.
                lastObservedRects.removeValue(forKey: window.windowId)
                continue
            }
            guard let rect = try? await window.getAxRect(.cancellable) else { continue }
            if let baseline = lastObservedRects[window.windowId] {
                if baseline != rect {
                    recordUserMove(of: window, rect: rect)
                    lastObservedRects[window.windowId] = rect
                }
            } else {
                lastObservedRects[window.windowId] = rect
            }
        }
    }

    /// Handles a monitor setup change: on the first run only records the setup key and parks hidden
    /// windows; on a real change repositions only members on a visible workspace that are not
    /// hidden in a corner, and re-parks hidden windows without touching saved positions.
    func handleSetupChangeIfNeeded(monitors: [MonitorInfo]) async {
        let newKey = ScratchpadStore.setupKey(monitors: monitors)
        // A light session can arrive before gcMonitors() has reconciled Monitor nodes with the fresh
        // monitors. Leave the setup change to the post-gcMonitors heavy session instead of acting
        // on stale Monitor nodes.
        if ScratchpadStore.setupKey(monitors: Monitor.all.map(\.info)) != newKey { return }
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        // Park with the fresh monitor info passed in, not the possibly-stale model monitor.
        let parkMonitor = monitors.first { $0.rect.topLeftCorner == focusedMonitor.rect.topLeftCorner } ?? monitors.first
        if let lastSetupKey {
            if lastSetupKey == newKey { return }
            self.lastSetupKey = newKey
            for window in allKnownWindows() where isMember(window) && !isHidden(window) &&
                window.nodeWorkspace?.isVisible == true && !window.isHiddenInCorner
            {
                let monitor = window.nodeWorkspace?.workspaceMonitorInfo ?? focusedMonitor
                let currentRect = try? await window.getAxRect(.cancellable)
                let target = targetRectForShow(
                    window: window,
                    bundleId: window.app.rawAppBundleId ?? "",
                    monitor: monitor,
                    setupKey: newKey,
                    currentRect: currentRect,
                )
                unparkWindow(window, to: target, on: monitor)
            }
        } else {
            self.lastSetupKey = newKey
        }
        // Hidden windows re-park at the corner on the fresh focused monitor without changing positions.
        if let parkMonitor {
            for window in allKnownWindows() where isMember(window) && isHidden(window) {
                let size = (try? await window.getAxRect(.cancellable))?.size ?? window.lastFloatingSize
                parkHiddenWindow(window, on: parkMonitor, monitors: monitors, size: size)
            }
        }
    }

    // MARK: - Persistence (world v2)

    /// Builds the world-persisted scratchpad snapshot from in-memory state only. No AX reads: the
    /// saved positions must not be affected by AeroSpace's own frame writes (parking, clamping or
    /// the on-screen window restore performed during termination).
    func makePersistedScratchpad() -> PersistedScratchpad {
        let hiddenWindows = hiddenWindowIds
            .sorted { $0.rawId < $1.rawId }
            .compactMap { Window.get(byId: $0) }
            .compactMap(persistedScratchpadWindow)
        let memberWindows = allKnownWindows()
            .filter { isMember($0) && !isHidden($0) }
            .sorted { $0.windowId.rawId < $1.windowId.rawId }
            .compactMap(persistedScratchpadWindow)
        return PersistedScratchpad(
            hiddenWindows: hiddenWindows,
            memberWindows: memberWindows,
            explicitMemberIds: persistedWindowIds(explicitMemberIds),
            excludedWindowIds: persistedWindowIds(excludedWindowIds),
        )
    }

    /// Restores hidden membership, explicit/excluded membership and every window's positions for
    /// every screen setup. Hidden windows are bound to the global scratchpad container and parked
    /// at the hideInCorner corner; an on-screen rect is never applied to them. Ids of windows that
    /// no longer exist are skipped.
    func restorePersistedScratchpad(_ persisted: PersistedScratchpad) async {
        let explicitIds = persisted.explicitMemberIds.compactMap { $0.window?.windowId }
        explicitMemberIds.formUnion(explicitIds)
        let excludedIds = persisted.excludedWindowIds.compactMap { $0.window?.windowId }
        excludedWindowIds.formUnion(excludedIds)
        for entry in persisted.memberWindows + persisted.hiddenWindows {
            guard let window = entry.id.window else { continue }
            if !entry.positions.isEmpty {
                windowPositions[window.windowId] = entry.positions.mapValues(\.rect)
            }
        }
        let setupKey = currentSetupKey()
        let monitors = globalSortedMonitorInfos
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        for entry in persisted.hiddenWindows {
            guard let window = entry.id.window else { continue }
            window.bind(to: macosScratchpadWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            hiddenWindowIds.insert(window.windowId)
            let savedRect = windowPositions[window.windowId]?[setupKey]
            let monitor = savedRect?.center.monitorApproximation ?? focusedMonitor
            parkHiddenWindow(window, on: monitor, monitors: monitors, size: savedRect?.size ?? window.lastFloatingSize)
        }
    }

    /// Disabling AeroSpace brings every hidden window back on screen as a floating window of the
    /// focused workspace at its saved/clamped rect. Hidden state, remembered positions and the
    /// store are left untouched, so `reparkHiddenAfterEnable` can restore the parked hidden state.
    func unhideAllForDisplay() {
        let workspace = globalFocus.workspace
        let monitor = workspace.workspaceMonitorInfo
        let setupKey = currentSetupKey()
        for id in hiddenWindowIds {
            guard let window = Window.get(byId: id) else { continue }
            let target = targetRectForShow(
                window: window,
                bundleId: window.app.rawAppBundleId ?? "",
                monitor: monitor,
                setupKey: setupKey,
                currentRect: nil,
            )
            window.bindAsFloatingWindow(to: workspace)
            unparkWindow(window, to: target, on: monitor)
        }
    }

    /// Re-enabling AeroSpace rebinds every hidden window to the global scratchpad container and
    /// parks it at the hideInCorner corner again without touching its remembered positions.
    func reparkHiddenAfterEnable() {
        let monitor = globalFocus.workspace.workspaceMonitorInfo
        let monitors = globalSortedMonitorInfos
        let setupKey = currentSetupKey()
        for id in hiddenWindowIds {
            guard let window = Window.get(byId: id) else { continue }
            window.bind(to: macosScratchpadWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            let savedSize = windowPositions[id]?[setupKey]?.size
            parkHiddenWindow(window, on: monitor, monitors: monitors, size: savedSize ?? window.lastFloatingSize)
        }
    }

    private func persistedScratchpadWindow(_ window: Window) -> PersistedScratchpadWindow? {
        guard let id = PersistedWindowId(window) else { return nil }
        return PersistedScratchpadWindow(
            id: id,
            positions: (windowPositions[window.windowId] ?? [:]).mapValues(PersistedRect.init),
        )
    }

    private func persistedWindowIds(_ ids: Set<OpaqueWindowId>) -> [PersistedWindowId] {
        ids
            .sorted { $0.rawId < $1.rawId }
            .compactMap { Window.get(byId: $0) }
            .compactMap(PersistedWindowId.init)
    }

    // MARK: - Native activation interception

    /// Records that any window was closed at `date`. Used to suppress scratchpad summon when the
    /// close makes macOS activate a hidden scratchpad window.
    func noteWindowClosed(_ window: Window, at date: Date = Date()) {
        lastWindowClosedAt = date
        // Drop every per-window scratchpad fact so closed windows cannot linger in the persisted
        // world or keep a listed window excluded after it is gone.
        let id = window.windowId
        hiddenWindowIds.remove(id)
        explicitMemberIds.remove(id)
        excludedWindowIds.remove(id)
        windowPositions.removeValue(forKey: id)
        memberFocusRecency.removeAll { $0 == id }
        lastObservedRects.removeValue(forKey: id)
    }

    /// Called only by the complete refresh session, after `refresh()`/`gcMonitors`. When macOS
    /// activates a scratchpad-hidden window (e.g. a Dock click), either redirect focus to a visible
    /// window of the app, or summon its hidden members when it has no visible window. A close-induced
    /// hidden activation is suppressed for `closeSuppressionInterval` and consumes the id change.
    @discardableResult
    func handleNativeActivationAfterRefresh(now: Date = Date()) async -> Bool {
        guard let nativeFocused = try? await getNativeFocusedWindow(.cancellable) else { return false }
        guard nativeFocused.windowId != lastKnownNativeFocusedWindowId else { return false }
        guard isHidden(nativeFocused) else { return false }
        if let closedAt = lastWindowClosedAt, now.timeIntervalSince(closedAt) <= closeSuppressionInterval {
            // Consume the close-induced jump so a later refresh with no focus change is a no-op, and
            // move focus to a real window (or Finder).
            lastKnownNativeFocusedWindowId = nativeFocused.windowId
            focusNonScratchpadWindow()
            return false
        }
        guard let bundleId = nativeFocused.app.rawAppBundleId else { return false }
        if let visible = mostRecentShownMember(forApp: bundleId) ?? firstVisibleWorkspaceWindow(forApp: bundleId) {
            _ = visible.focusWindow()
            visible.nativeFocus()
            return true
        }
        await showHiddenMembers(forApp: bundleId, origin: .dock)
        if let shown = mostRecentShownMember(forApp: bundleId) {
            _ = shown.focusWindow()
            shown.nativeFocus()
        }
        return true
    }

    // MARK: - Show / toggle / summon

    /// Records that a shown member window got focus, so toggle can focus the most recent one.
    func noteFocusedMember(_ window: Window?) {
        guard let window, isMember(window), !isHidden(window) else { return }
        memberFocusRecency.removeAll { $0 == window.windowId }
        memberFocusRecency.insert(window.windowId, at: 0)
    }

    /// The most recent shown act-able member of an app, falling back to the lowest raw window id.
    func mostRecentShownMember(forApp bundleId: String) -> Window? {
        let shown = actableMembers(forApp: bundleId).filter { !isHidden($0) }
        for id in memberFocusRecency {
            if let window = shown.first(where: { $0.windowId == id }) {
                return window
            }
        }
        return shown.min { $0.windowId.rawId < $1.windowId.rawId }
    }

    /// The rect to restore a member window to when showing it on `monitor`.
    /// Precedence: per-window position for this setup, saved per-app entry for this monitor,
    /// carried-over per-app fallback, and finally the window's current on-screen frame. Never writes the store.
    func targetRectForShow(
        window: Window,
        bundleId: String,
        monitor: MonitorInfo,
        setupKey: String,
        currentRect: Rect? = nil,
    ) -> Rect {
        let visibleRect = monitor.visibleRect
        if let rect = windowPositions[window.windowId]?[setupKey] {
            return carriedPerWindowRect(rect, onto: monitor)
        }
        if let saved = store.saved(bundleId: bundleId, setupKey: setupKey, monitorTopLeft: monitor.rect.topLeftCorner) {
            return clampedRect(saved.rect, into: visibleRect)
        }
        if let fallback = store.fallback(bundleId: bundleId, setupKey: setupKey, excludingMonitorTopLeft: monitor.rect.topLeftCorner) {
            return clampedRect(carriedRect(fallback, onto: visibleRect), into: visibleRect)
        }
        // A hidden, corner-parked or off-workspace window's AX rect is its parking rect, never its position.
        if hasReliableOnScreenRect(window), let currentRect = currentRect ?? currentAxRectForShow(window) {
            return clampedRect(currentRect, into: visibleRect)
        }
        let size = window.lastFloatingSize ?? visibleRect.size
        return clampedRect(
            Rect(topLeftX: visibleRect.minX, topLeftY: visibleRect.minY, width: size.width, height: size.height),
            into: visibleRect,
        )
    }

    /// A per-window position for the current setup. When it was last seen on another monitor of
    /// the setup, carry its relative position over to `monitor` and clamp. Never rewrites the entry.
    private func carriedPerWindowRect(_ rect: Rect, onto monitor: MonitorInfo) -> Rect {
        let sourceMonitor = rect.center.monitorApproximation
        if sourceMonitor.rect.topLeftCorner == monitor.rect.topLeftCorner {
            return clampedRect(rect, into: monitor.visibleRect)
        }
        let targetTopLeft = restoreFloatingWindowTopLeft(
            proportionalPosition: floatingWindowProportionalPosition(of: rect.topLeftCorner, in: sourceMonitor.rect),
            in: monitor.visibleRect,
            windowSize: rect.size,
        )
        return clampedRect(
            Rect(topLeftX: targetTopLeft.x, topLeftY: targetTopLeft.y, width: rect.width, height: rect.height),
            into: monitor.visibleRect,
        )
    }

    /// Binds a member window floating into the focused workspace, unparks it at its remembered rect
    /// on the focused monitor and focuses it.
    func showMember(
        _ window: Window,
        origin: ScratchpadOrigin,
        event: String = "scratchpad.shown",
        focus: Bool = true,
        updateRecency: Bool = true,
    ) async {
        let workspace = globalFocus.workspace
        let monitor = workspace.workspaceMonitorInfo
        // Same rule as focusShownMemberOnFocusedWorkspace: only an on-screen rect is a position.
        let currentRect: Rect? = hasReliableOnScreenRect(window) ? (try? await window.getAxRect(.cancellable)) : nil
        window.bindAsFloatingWindow(to: workspace)
        let target = targetRectForShow(
            window: window,
            bundleId: window.app.rawAppBundleId ?? "",
            monitor: monitor,
            setupKey: currentSetupKey(),
            currentRect: currentRect,
        )
        hiddenWindowIds.remove(window.windowId)
        unparkWindow(window, to: target, on: monitor)
        if updateRecency {
            noteFocusedMember(window)
        }
        telemetryLog(event, payload: scratchpadTelemetryPayload(
            appBundleId: window.app.rawAppBundleId,
            windowId: window.windowId,
            origin: origin,
        ))
        if focus {
            _ = window.focusWindow()
            window.nativeFocus()
        }
    }

    /// Focuses an already shown member. A member sitting on another workspace is moved to the focused
    /// workspace and focused monitor without switching workspaces.
    func focusShownMemberOnFocusedWorkspace(_ window: Window) async {
        let workspace = globalFocus.workspace
        if window.nodeWorkspace !== workspace {
            let monitor = workspace.workspaceMonitorInfo
            // A member parked at the hideInCorner corner (e.g. on a workspace that is not visible) has a
            // parking rect as its AX rect: never treat that as its position, fall back to lastFloatingSize.
            let currentRect: Rect? = hasReliableOnScreenRect(window) ? (try? await window.getAxRect(.cancellable)) : nil
            // Drop the corner-parked state before moving the window on screen, so the next refresh's
            // unhideFromCorner() cannot overwrite the rect computed by targetRectForShow below.
            if window.isHiddenInCorner {
                window.clearHiddenInCornerStateWithoutApplyingFrame()
            }
            window.bindAsFloatingWindow(to: workspace)
            hiddenWindowIds.remove(window.windowId)
            let target = targetRectForShow(
                window: window,
                bundleId: window.app.rawAppBundleId ?? "",
                monitor: monitor,
                setupKey: currentSetupKey(),
                currentRect: currentRect,
            )
            unparkWindow(window, to: target, on: monitor)
        }
        noteFocusedMember(window)
        _ = window.focusWindow()
        window.nativeFocus()
    }

    /// Shows every currently hidden member of an app. Returns how many windows were shown.
    @discardableResult
    func showHiddenMembers(forApp bundleId: String, origin: ScratchpadOrigin) async -> Int {
        let hidden = actableMembers(forApp: bundleId).filter { isHidden($0) }
        guard !hidden.isEmpty else { return 0 }
        let recencySnapshot = memberFocusRecency
        for window in hidden {
            await showMember(window, origin: origin, event: "scratchpad.shown", focus: false, updateRecency: false)
        }
        memberFocusRecency = recencySnapshot
        if let target = mostRecentShownMember(forApp: bundleId) {
            noteFocusedMember(target)
            _ = target.focusWindow()
            target.nativeFocus()
        }
        return hidden.count
    }

    /// `scratchpad show`: show all hidden members, else focus the most recent shown member.
    func showApp(_ bundleId: String, origin: ScratchpadOrigin) async -> BinaryExitCode {
        await revealApp(bundleId, origin: origin)
    }

    /// `scratchpad summon`: show hidden members or focus the most recent shown member. Never hides.
    func summonApp(_ bundleId: String, origin: ScratchpadOrigin) async -> BinaryExitCode {
        await revealApp(bundleId, origin: origin)
    }

    /// `scratchpad toggle`: any hidden -> show them; none focused -> focus most recent shown;
    /// otherwise hide all members. With no act-able members, focus a tiled window of the app instead.
    func toggleApp(_ bundleId: String, origin: ScratchpadOrigin) async -> BinaryExitCode {
        let members = actableMembers(forApp: bundleId)
        if members.isEmpty {
            guard let tiled = appWindows(bundleId: bundleId).first(where: { $0.parent is TilingContainer }) else {
                return .fail
            }
            _ = tiled.focusWindow()
            tiled.nativeFocus()
            return .succ
        }
        let hidden = members.filter { isHidden($0) }
        if !hidden.isEmpty {
            await showHiddenMembers(forApp: bundleId, origin: origin)
            return .succ
        }
        let focusedWindowId = globalFocus.windowOrNil?.windowId
        if !members.contains(where: { $0.windowId == focusedWindowId }) {
            guard let recent = mostRecentShownMember(forApp: bundleId) else { return .fail }
            await focusShownMemberOnFocusedWorkspace(recent)
            return .succ
        }
        let recencySnapshot = memberFocusRecency
        var didHide = false
        for window in members {
            if await hideMember(window, origin: origin, event: "scratchpad.hidden", moveFocus: false) {
                didHide = true
            }
        }
        memberFocusRecency = recencySnapshot
        if didHide {
            focusNonScratchpadWindow()
        }
        return .succ
    }

    private func revealApp(_ bundleId: String, origin: ScratchpadOrigin) async -> BinaryExitCode {
        if await showHiddenMembers(forApp: bundleId, origin: origin) > 0 {
            return .succ
        }
        guard let member = mostRecentShownMember(forApp: bundleId) else { return .fail }
        await focusShownMemberOnFocusedWorkspace(member)
        return .succ
    }

    // MARK: - Remove / hide all

    /// `scratchpad remove`: a hidden member is shown first into the focused workspace at its
    /// remembered rect. The explicit flag is cleared, and a listed app's window becomes excluded
    /// for its window lifetime. A visible window stays floating where it is.
    func removeFromScratchpad(_ window: Window, origin: ScratchpadOrigin) async {
        if isHidden(window) {
            await showMember(window, origin: origin, event: "scratchpad.shown")
        }
        explicitMemberIds.remove(window.windowId)
        excludedWindowIds.remove(window.windowId)
        // Only floating windows can be members: a tiled window is never tagged excluded, so it can
        // still become a member if the user later floats it. A hidden window was shown above and is
        // floating by now.
        if window.isFloating, isListedApp(window.app.rawAppBundleId) {
            excludedWindowIds.insert(window.windowId)
        }
        memberFocusRecency.removeAll { $0 == window.windowId }
    }

    /// `scratchpad hide --all`: hides every currently shown member (adding no members), then moves
    /// focus to a non-scratchpad window. Returns how many windows were hidden.
    @discardableResult
    func hideAllShowing(origin: ScratchpadOrigin) async -> Int {
        let shown = allKnownWindows().filter { isMember($0) && !isHidden($0) }
        let recencySnapshot = memberFocusRecency
        var count = 0
        for window in shown {
            if await hideMember(window, origin: origin, event: "scratchpad.hidden", moveFocus: false) {
                count += 1
            }
        }
        memberFocusRecency = recencySnapshot
        if count > 0 {
            focusNonScratchpadWindow()
        }
        return count
    }

    private func clampedRect(_ rect: Rect, into visibleRect: Rect) -> Rect {
        let (topLeft, size) = clampFloatingWindowRect(rect, into: visibleRect)
        return Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height)
    }

    /// Carries a saved position's relative position on its saved monitor over to `target`.
    private func carriedRect(_ saved: SavedScratchpadPosition, onto target: Rect) -> Rect {
        let relativeX = saved.monitorWidth == 0 ? 0 : (saved.topLeft.x - saved.monitorTopLeft.x) / saved.monitorWidth
        let relativeY = saved.monitorHeight == 0 ? 0 : (saved.topLeft.y - saved.monitorTopLeft.y) / saved.monitorHeight
        return Rect(
            topLeftX: target.topLeftX + relativeX * target.width,
            topLeftY: target.topLeftY + relativeY * target.height,
            width: saved.width,
            height: saved.height,
        )
    }

    private func currentAxRectForShow(_ window: Window) -> Rect? {
        guard let macWindow = window as? MacWindow else { return nil }
        return macWindow.macApp.getAxRectForTermination(macWindow.windowId)
    }

    private func isZoomApp(_ window: Window) -> Bool {
        (window.app as? MacApp)?.appId == .zoom || window.app.rawAppBundleId == KnownBundleId.zoom.rawValue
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
