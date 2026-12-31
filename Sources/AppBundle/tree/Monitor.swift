import AppKit
import Common

@MainActor private var pointToMonitor: [Point: Monitor] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    fileprivate var _info: MonitorInfo
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self._info = info
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        info.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(pointToMonitor.values) }
}

@MainActor func rearrangeMonitors() {
    var newMonitorPoints = globalUnsortedMonitorInfos.grouped(by: { $0.rect.topLeftCorner }).mapValues { $0.singleOrNil().orDie() }

    var oldPointToMonitor = pointToMonitor
    pointToMonitor = [:]

    var newPointToClosestOldPoint = [Point: Point]()
    var oldPointToClosestNewPoint = [Point: Point]()

    for point in newMonitorPoints.keys {
        newPointToClosestOldPoint[point] = oldPointToMonitor.keys.minBy { ($0 - point).vectorLength }
    }

    for point in oldPointToMonitor.keys {
        oldPointToClosestNewPoint[point] = newMonitorPoints.keys.minBy { ($0 - point).vectorLength }
    }

    for (newPoint, closestOldPoint) in newPointToClosestOldPoint {
        if oldPointToClosestNewPoint[closestOldPoint] == newPoint { // Closest points of each other
            pointToMonitor[newPoint] = oldPointToMonitor.removeValue(forKey: closestOldPoint)
            pointToMonitor[newPoint].orDie()._info = newMonitorPoints.removeValue(forKey: newPoint).orDie()
        }
    }

    var monitors = oldPointToMonitor.values.sortedBy { $0.info.rect.topLeftCorner.vectorLength } // [Monitor]
    let monitorInfos = newMonitorPoints.values.sortedBy { $0.rect.topLeftCorner.vectorLength } // [MonitorInfo]

    let mainMonitor = pointToMonitor[Point(x: 0, y: 0)] ?? pointToMonitor.first?.value
    while monitors.count > monitorInfos.count, let mainMonitor {
        let monitor = monitors.removeLast()
        for child in monitor.children {
            switch child.nodeCases {
                case .floatingWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosScratchpadWindowsContainer,
                     .macosPopupWindowsContainer,
                     .monitor,
                     .tilingContainer,
                     .window,
                     .workspace: illegalChildParentRelation(child: child, parent: monitor)
                case .workspacesContainer(let it):
                    for workspace in it.children {
                        workspace.bind(to: mainMonitor.getWorkspacesContainerOrCreate(), adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    }
            }
        }
    }

    for j in monitors.indices {
        monitors[j]._info = monitorInfos.getOrNil(atIndex: j).orDie()
        pointToMonitor[monitors[j].info.rect.topLeftCorner] = monitors[j]
    }

    var i = monitors.count
    while let monitorInfo = monitorInfos.getOrNil(atIndex: i) {
        let monitor = Monitor(monitorInfo)
        monitors.append(monitor)
        pointToMonitor[monitor.info.rect.topLeftCorner] = monitor
        i += 1
    }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace { // todo revisit this API
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        if let existing = pointToMonitor[rect.topLeftCorner] {
            return existing
        }
        rearrangeMonitors() // If monitor configuration changed
        // Normally, recursion should happen only once more because we must take the value from the cache
        // (Unless, monitor configuration data race happens)
        return self.toMonitorOrRearrangeMonitors()
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool { // todo revisit this API (new name: setVisibleWorkspace)
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

@MainActor var lastKnownMonitorTopology: [MonitorProfile.MonitorEntry] = []

/// The stored snapshots (`Monitor._info`) are only refreshed by `rearrangeMonitors()`.
/// Comparing them against the fresh screen readings catches every change macOS reports — a
/// different screen count, a switched screen with the same origin (lid-closed plug/unplug),
/// a resolution change, or a Dock move that only changes `visibleRect`.
@MainActor private func storedMonitorsMatchFreshInfos(_ freshInfos: [MonitorInfo]) -> Bool {
    guard pointToMonitor.count == freshInfos.count else { return false }
    for info in freshInfos {
        guard let monitor = pointToMonitor[info.rect.topLeftCorner] else { return false }
        let stored = monitor.info
        if stored.name != info.name ||
            stored.isMain != info.isMain ||
            !rectsEqual(stored.rect, info.rect) ||
            !rectsEqual(stored.visibleRect, info.visibleRect)
        {
            return false
        }
    }
    return true
}

private func rectsEqual(_ lhs: Rect, _ rhs: Rect) -> Bool {
    lhs.topLeftX == rhs.topLeftX && lhs.topLeftY == rhs.topLeftY &&
        lhs.width == rhs.width && lhs.height == rhs.height
}

/// Everything about the screens that layout depends on. Used to watch the screens while macOS is
/// still finishing a display reconfiguration.
@MainActor func monitorInfoSignature(_ infos: [MonitorInfo]) -> String {
    infos.map { info in
        let rect = info.rect
        let visible = info.visibleRect
        return "\(info.name)|\(rect.topLeftX),\(rect.topLeftY),\(rect.width),\(rect.height)|\(visible.topLeftX),\(visible.topLeftY),\(visible.width),\(visible.height)"
    }.joined(separator: ";")
}

@MainActor private var screenChangeWatchGeneration = 0

/// macOS finishes a display reconfiguration *after* it notifies about it: the Dock may only move to
/// the remaining screen seconds later, and no further notification is posted for that. Watch the
/// screen readings for a while and refresh again whenever they change — otherwise windows keep the
/// usable area from before the Dock moved (e.g. they stay too tall and extend behind the Dock).
@MainActor func watchScreensAfterChange() {
    if isUnitTest { return } // the watcher schedules real refresh sessions; tests drive gcMonitors directly
    screenChangeWatchGeneration += 1
    let generation = screenChangeWatchGeneration
    telemetryLog("screenWatch.started")
    Task.startUnstructured { @MainActor in
        var previousSignature = monitorInfoSignature(globalUnsortedMonitorInfos)
        var stableChecksSinceChange = 0
        var sawChange = false
        for tick in 0 ..< 100 { // up to ~10s
            try? await Task.sleep(for: .milliseconds(100))
            guard generation == screenChangeWatchGeneration else { return }
            guard TrayMenuModel.shared.isEnabled else { return }
            var signature = monitorInfoSignature(globalUnsortedMonitorInfos)
            // AppKit's own screen readings can stay stale after the Dock moves (it doesn't announce
            // the new usable area). Ask a freshly started process once a second.
            if tick % 10 == 4 {
                let fresh = await readScreenGeometriesFromFreshProcess()
                guard generation == screenChangeWatchGeneration else { return }
                guard TrayMenuModel.shared.isEnabled else { return }
                if let fresh, !fresh.isEmpty {
                    signature = monitorInfoSignature(globalUnsortedMonitorInfos)
                    let freshSignature = monitorInfoSignature(fresh.map(\.monitorInfo))
                    if freshSignature != signature {
                        screenGeometryOverride = ScreenGeometryOverride(
                            geometries: fresh,
                            appKitGeometries: currentScreenGeometries(),
                        )
                        signature = freshSignature
                        telemetryLog("screenWatch.freshProcessDiffers", payload: compactTelemetry(
                            ("monitors", monitorTelemetryValue(fresh.map(\.monitorInfo))),
                        ))
                    }
                }
            }
            if signature != previousSignature {
                previousSignature = signature
                sawChange = true
                stableChecksSinceChange = 0
                telemetryLog("screenWatch.changeDetected", payload: compactTelemetry(
                    ("monitors", monitorTelemetryValue(globalUnsortedMonitorInfos)),
                ))
                scheduleCancellableCompleteRefreshSession(.globalObserver("screenWatch"))
            } else if sawChange {
                stableChecksSinceChange += 1
                if stableChecksSinceChange >= 20 { return } // stable for 2s after the last change
            }
        }
    }
}

@MainActor private func monitorTelemetryValue(_ infos: [MonitorInfo]) -> TelemetryValue {
    .array(infos.map { info in
        .object(compactTelemetry(
            ("name", .string(info.name)),
            ("rect", telemetryRectValue(info.rect)),
            ("visibleRect", telemetryRectValue(info.visibleRect)),
            ("isMain", .bool(info.isMain)),
        ))
    })
}

@MainActor func gcMonitors() async {
    let freshInfos = globalUnsortedMonitorInfos
    let previousInfos = Monitor.all.map(\.info)
    let monitorsChanged = !storedMonitorsMatchFreshInfos(freshInfos)
    if monitorsChanged {
        rearrangeMonitors()
    }
    let currentTopology = freshInfos
        .map { MonitorProfile.MonitorEntry(width: $0.rect.width, height: $0.rect.height) }
    let topologyChanged = currentTopology != lastKnownMonitorTopology
    guard topologyChanged || monitorsChanged else { return }
    telemetryLog("monitor.changed", payload: compactTelemetry(
        ("monitorsChanged", .bool(monitorsChanged)),
        ("topologyChanged", .bool(topologyChanged)),
        ("monitors", monitorTelemetryValue(freshInfos)),
        ("previousMonitors", monitorTelemetryValue(previousInfos)),
    ))
    if monitorsChanged {
        watchScreensAfterChange()
    }
    if topologyChanged {
        lastKnownMonitorTopology = currentTopology
        // Profiles are matched and applied on the screen-size topology only: applying a profile can
        // force-rebuild zones, which must not churn on a Dock move. Zone containers are still
        // re-evaluated below on any screen change (including a visibleRect-only one).
        await applyMatchingMonitorProfile()
    }
    for workspace in Workspace.all {
        workspace.ensureZoneContainers(for: workspace.workspaceMonitorInfo)
    }
    // Floating windows keep their absolute frame. When the screen shrinks or moves (unplugging the
    // ultrawide, the Dock appearing) they can end up off-screen or taller than the screen.
    await clampFloatingWindowsToTheirScreen()
    updateTrayText()
}

@MainActor private func clampFloatingWindowsToTheirScreen() async {
    // Only visible workspaces: windows of hidden workspaces are parked in a corner, and get fitted
    // when their workspace becomes visible (see MacWindow.unhideFromCorner)
    for workspace in Workspace.all where workspace.isVisible {
        let visibleRect = workspace.workspaceMonitorInfo.visibleRect
        for window in workspace.floatingWindows {
            guard let rect = (try? await window.getAxRect(.cancellable)) ?? nil else { continue }
            let clamped = clampFloatingWindowRect(rect, into: visibleRect)
            guard clamped.topLeft.x != rect.minX || clamped.topLeft.y != rect.minY ||
                clamped.size.width != rect.width || clamped.size.height != rect.height
            else { continue }
            window.setAxFrame(clamped.topLeft, clamped.size)
        }
    }
}
