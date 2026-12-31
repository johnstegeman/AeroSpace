import AppKit
import Common

@MainActor private var workspaceNameToWorkspace: [String: Workspace] = [:]

final class Workspace: TreeNode, NonLeafTreeNodeObject, Hashable, Comparable {
    let name: String
    nonisolated private let nameLogicalSegments: StringLogicalSegments
    /// Active zone containers keyed by name ("left", "center", "right"). Empty when zones are inactive.
    var zoneContainers: [String: TilingContainer] = [:]
    /// Monitor profile that was active when zones were last activated. Used to save zone memory on deactivation.
    var activeZoneProfile: MonitorProfile? = nil
    /// Root container orientation saved before zone activation, restored when zones are deactivated.
    var savedRootOrientation: Orientation? = nil
    /// One-shot hint: place the next new tiling window in this zone, then clear. Set by focus-zone on an empty zone.
    var focusedZone: String? = nil
    /// MRU order of zone names.
    var mruZones: [String] = []
    /// Saved zone weights (proportions) for the active zone layout.
    var savedZoneWeights: [String: CGFloat]? = nil
    /// Zone that is currently collapsed because zone-focus-mode is active.
    var focusModeZone: String? = nil
    /// Snapshot of the workspace state before meeting mode was activated.
    var meetingModeSnapshot: MeetingModeSnapshot? = nil
    /// The zone definitions currently active in this workspace (empty if zones are inactive).
    var activeZoneDefinitions: [ZoneDefinition] = []

    @MainActor private init(_ name: String) {
        self.name = name
        self.nameLogicalSegments = name.toLogicalSegments()
        let container = mainMonitorInfo.toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        super.init(parent: container, adaptiveWeight: 0, index: 0)
        check(forceAssignedMonitorInfo?.toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(self) != false)
    }

    @MainActor static var all: [Workspace] {
        workspaceNameToWorkspace.values.sorted()
    }

    @MainActor static func getOrCreate(byName name: String) -> Workspace {
        if let existing = workspaceNameToWorkspace[name] {
            return existing
        } else {
            let workspace = Workspace(name)
            workspaceNameToWorkspace[name] = workspace
            return workspace
        }
    }

    nonisolated static func < (lhs: Workspace, rhs: Workspace) -> Bool {
        lhs.nameLogicalSegments < rhs.nameLogicalSegments
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        workspaceMonitorInfo.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Workspace")
    }

    @MainActor
    var description: String {
        let description = [
            ("name", name),
            ("isVisible", String(isVisible)),
            ("isEffectivelyEmpty", String(isEffectivelyEmpty)),
            ("doKeepAlive", String(config.persistentWorkspaces.contains(name))),
        ].map { "\($0.0): \(String(describing: $0.1).singleQuoted)" }.joined(separator: ", ")
        return "Workspace(\(description))"
    }

    @MainActor static func forceAssignWorkspaces() {
        for ws in workspaceNameToWorkspace.values {
            check(ws.forceAssignedMonitorInfo?.bindWorkspace(ws) != false)
        }
    }

    @MainActor static func garbageCollectUnusedWorkspaces() {
        for name in config.persistentWorkspaces {
            _ = getOrCreate(byName: name) // Make sure that all persistent workspaces are "cached"
        }
        let garbage = workspaceNameToWorkspace.values.filter { workspace in
            !config.persistentWorkspaces.contains(workspace.name) &&
                workspace.isEffectivelyEmpty &&
                !workspace.isVisible &&
                workspace.name != globalFocus.workspace.name
        }
        for workspace in garbage {
            workspaceNameToWorkspace.removeValue(forKey: workspace.name)
            workspace.unbindFromParent()
        }
    }

    nonisolated static func == (lhs: Workspace, rhs: Workspace) -> Bool {
        check((lhs === rhs) == (lhs.name == rhs.name), "lhs: \(lhs) rhs: \(rhs)")
        return lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(name) }
}


/// Horizontal weight of a zone container.
///
/// `TreeNode.getWeight` dies for detached nodes (e.g. a workspace that is currently not bound to a monitor,
/// which happens during startup and on monitor reconfiguration). Zone containers are direct children of the
/// root tiling container, so `adaptiveWeight` carries the same information and is always safe to read.
@MainActor
func zoneHorizontalWeight(_ container: TilingContainer) -> CGFloat? {
    guard container.parent != nil else { return nil }
    if let root = container.parent as? TilingContainer, root.layout == .tiles, root.orientation == .h {
        return container.rawAdaptiveWeight
    }
    guard container.nodeWorkspace?.parent != nil else { return nil }
    return container.getWeight(.h)
}

/// `TreeNode.setWeight` dies when the container is detached from the tree or when its parent is not a
/// horizontal tiling container. Zone weights are always horizontal, so skip instead of dying.
@MainActor
@discardableResult
func setZoneHorizontalWeight(_ container: TilingContainer, _ newValue: CGFloat) -> Bool {
    guard let root = container.parent as? TilingContainer, root.orientation == .h, root.layout == .tiles else { return false }
    container.setWeight(.h, newValue)
    return true
}

extension Workspace {
    struct MeetingModeSnapshot {
        let zoneDefinitions: [ZoneDefinition]
        let windowZoneAssignments: [OpaqueWindowId: String?]
        let zoneWindowOrder: [String: [OpaqueWindowId]]
        let previouslyFocusedWindowId: OpaqueWindowId?
        let focusedZone: String?
        let savedZoneWeights: [String: CGFloat]?
        let focusModeZone: String?
        let previousActiveZonePresetName: String?
    }

    @MainActor
    private func zoneGeometryMatches(_ monitor: MonitorInfo) -> Bool {
        guard !zoneContainers.isEmpty else { return true }
        let currentProfile = MonitorProfile([monitor])
        guard activeZoneProfile == nil || activeZoneProfile == currentProfile else { return false }
        let totalWeight = activeZoneDefinitions
            .compactMap { zoneContainers[$0.id].flatMap(zoneHorizontalWeight) }
            .reduce(0, +)
        let expectedWidth = monitor.visibleRectPaddedByOuterGaps.width
        guard totalWeight > 0, expectedWidth > 0 else { return true }
        let widthRatio = totalWeight / expectedWidth
        return widthRatio >= 0.9 && widthRatio <= 1.1
    }

    @MainActor
    func currentLiveZoneDefinitions() -> [ZoneDefinition] {
        let defs = activeZoneDefinitions
        guard !defs.isEmpty else { return config.zones.zones }
        let saved = savedZoneWeights
        var raw: [(id: String, weight: CGFloat, layout: Layout)] = []
        for def in defs {
            let container = zoneContainers[def.id]
            let weight = saved?[def.id] ?? container.flatMap(zoneHorizontalWeight) ?? CGFloat(def.width)
            let layout = container?.layout ?? def.layout
            raw.append((def.id, weight, layout))
        }
        let total = raw.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return config.zones.zones }
        return raw.map { ZoneDefinition(id: $0.id, width: Double($0.weight / total), layout: $0.layout) }
    }

    @MainActor
    func reapplyZoneFocusModeIfNeeded() {
        guard let saved = savedZoneWeights, let focusModeZone else { return }
        guard zoneContainers[focusModeZone] != nil else {
            savedZoneWeights = nil
            self.focusModeZone = nil
            return
        }
        let nonFocusedCount = CGFloat(activeZoneDefinitions.count - 1)
        let totalWeight = saved.values.reduce(0, +)
        guard totalWeight > 0 else { return }
        for def in activeZoneDefinitions {
            guard let container = zoneContainers[def.id] else { continue }
            if def.id == focusModeZone {
                let focusedWeight = max(0, totalWeight - CGFloat(config.zones.focusModeCollapsedWidth) * max(0, nonFocusedCount))
                setZoneHorizontalWeight(container, focusedWeight)
            } else {
                setZoneHorizontalWeight(container, CGFloat(config.zones.focusModeCollapsedWidth))
            }
        }
    }

    @MainActor
    func zoneContaining(_ window: Window) -> (name: String, container: TilingContainer)? {
        let zoneContainer = window.parents
            .first(where: { ($0 as? TilingContainer)?.isZoneContainer == true }) as? TilingContainer
        guard let zoneContainer else { return nil }
        guard let zoneName = zoneContainers.first(where: { $0.value === zoneContainer })?.key else { return nil }
        return (zoneName, zoneContainer)
    }

    @MainActor
    func newWindowInsertionPolicy(for zoneName: String) -> ZoneNewWindowPolicy {
        config.zones.behavior[zoneName]?.newWindow ?? .afterFocused
    }

    @MainActor
    func bindingDataForNewWindow(inZone zoneName: String, zone: TilingContainer) -> BindingData {
        switch newWindowInsertionPolicy(for: zoneName) {
            case .append:
                return BindingData(parent: zone, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case .afterFocused:
                if let (parent, index) = zone.mostRecentWindowRecursive?.nearestAliveTilingParent() {
                    return BindingData(
                        parent: parent,
                        adaptiveWeight: WEIGHT_AUTO,
                        index: index + 1,
                    )
                }
                return BindingData(parent: zone, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case .appendHidden:
                let preservedMru = zone.layout == .stack ? zone.mostRecentChild : nil
                return BindingData(
                    parent: zone,
                    adaptiveWeight: WEIGHT_AUTO,
                    index: INDEX_BIND_LAST,
                    preferredMostRecentChildAfterBind: preservedMru,
                )
        }
    }

    @MainActor
    func ensureZoneContainers(for monitor: MonitorInfo, force: Bool = false) {
        guard monitor.isStableTopologyMonitor else { return }
        let shouldHaveZones = monitor.isUltrawide && !zonesDisabledByProfile
        if shouldHaveZones && zoneContainers.isEmpty {
            activateZones(monitorWidth: monitor.visibleRect.width)
        } else if shouldHaveZones && !zoneContainers.isEmpty && (force || !zoneGeometryMatches(monitor)) {
            if meetingModeSnapshot != nil {
                rebuildZoneContainers(
                    for: monitor,
                    zoneDefinitions: activeZoneDefinitions,
                    saveZoneAssignments: false,
                    shouldRestoreZoneMemory: false,
                )
            } else {
                rebuildZoneContainers(for: monitor, zoneDefinitions: config.zones.zones)
            }
        } else if !shouldHaveZones && !zoneContainers.isEmpty {
            // A non-ultrawide screen can't hold the columns: drop them and leave the workspace as a
            // single accordion, so the focused window fills the usable screen. Zone assignments are
            // saved on deactivate, so plugging the ultrawide back in restores them.
            let rootLayout: Layout? = !monitor.isUltrawide && !zonesDisabledByProfile ? .accordion : nil
            if let snapshot = meetingModeSnapshot {
                activeZonePresetName = snapshot.previousActiveZonePresetName
                meetingModeSnapshot = nil
                deactivateZones(saveAssignments: false, rootLayout: rootLayout, zoneStateIsGone: true)
            } else {
                deactivateZones(rootLayout: rootLayout, zoneStateIsGone: true)
            }
        }
    }

    @MainActor
    func rebuildZoneContainers(
        for monitor: MonitorInfo,
        zoneDefinitions: [ZoneDefinition],
        saveZoneAssignments: Bool = true,
        shouldRestoreZoneMemory: Bool = true
    ) {
        if !zoneContainers.isEmpty {
            deactivateZones(saveAssignments: saveZoneAssignments)
        }
        activateZones(
            monitorWidth: monitor.visibleRect.width,
            zoneDefinitions: zoneDefinitions,
            shouldRestoreZoneMemory: shouldRestoreZoneMemory,
        )
    }

    @MainActor
    private func activateZones(
        monitorWidth: CGFloat,
        zoneDefinitions: [ZoneDefinition] = config.zones.zones,
        shouldRestoreZoneMemory: Bool = true
    ) {
        for case let container as TilingContainer in rootTilingContainer.children where container.isZoneContainer {
            container.isZoneContainer = false
        }
        activeZoneProfile = MonitorProfile([workspaceMonitorInfo])
        activeZoneDefinitions = zoneDefinitions
        savedRootOrientation = savedRootOrientation ?? rootTilingContainer.orientation
        rootTilingContainer.changeOrientation(.h)
        rootTilingContainer.layout = .tiles
        for def in activeZoneDefinitions {
            let container = TilingContainer(
                parent: rootTilingContainer,
                adaptiveWeight: monitorWidth * def.width,
                .h,
                def.layout,
                index: INDEX_BIND_LAST,
            )
            container.isZoneContainer = true
            zoneContainers[def.id] = container
        }
        telemetryLog("zone.activated", payload: compactTelemetry(
            ("monitorName", .string(workspaceMonitorInfo.name)),
            ("presetName", telemetryString(activeZonePresetName)),
            ("workspace", .string(name)),
            ("zoneCount", .int(activeZoneDefinitions.count))
        ))
        if shouldRestoreZoneMemory {
            restoreWindowPlacementsAfterZoneActivation()
        }
        normalizeContainers()
        logZoneSnapshotTelemetry(in: self, reason: "zone-activated")
    }

    @MainActor
    func restoreWindowPlacementsAfterZoneActivation() {
        let profile = MonitorProfile([workspaceMonitorInfo])
        let defs = activeZoneDefinitions
        let windows = rootTilingContainer.allLeafWindowsRecursive
        for window in windows {
            let decision: WindowTilingPlacementDecision?
            if let appBundleId = window.app.rawAppBundleId,
               let zoneName = config.zones.appRouting[appBundleId]
            {
                decision = resolveZonePlacement(preferredZoneName: zoneName, source: .appRouting)
            } else if let zoneName = ZoneMemory.shared.rememberedZone(for: window, profile: profile) {
                decision = resolveZonePlacement(preferredZoneName: zoneName, source: .zoneMemory)
            } else if let zoneName = window.lastPlacementRecord?.zoneName {
                decision = resolveZonePlacement(preferredZoneName: zoneName, source: .lastKnownZone)
            } else {
                decision = resolveZonePlacement(
                    preferredZoneName: defs.isEmpty ? nil : defs[defs.count / 2].id,
                    source: .middleZoneFallback
                )
            }
            guard let decision else { continue }
            let binding = decision.bindingData
            window.bind(to: binding.parent, adaptiveWeight: binding.adaptiveWeight, index: binding.index)
            binding.preferredMostRecentChildAfterBind?.markAsMostRecentChild()
            recordPlacement(decision, for: window)
            broadcastWindowRouted(decision, for: window)
        }
    }

    @MainActor
    private func deactivateZones(saveAssignments: Bool = true, rootLayout: Layout? = nil, zoneStateIsGone: Bool = false) {
        // Re-binding windows marks the last one moved as the most recent child, so remember which
        // window should end up in front: the focused one, or this workspace's remembered window when
        // the workspace isn't focused (every workspace is deactivated on a screen change).
        let frontWindow = globalFocus.windowOrNil?.takeIf { $0.nodeWorkspace === self }
            ?? rootTilingContainer.mostRecentWindowRecursive
        let previousZoneCount = activeZoneDefinitions.count
        let previousPresetName = activeZonePresetName
        if saveAssignments, let profile = activeZoneProfile {
            ZoneMemory.shared.withBatchUpdate {
                for zoneName in activeZoneDefinitions.map(\.id) {
                    guard let zone = zoneContainers[zoneName] else { continue }
                    for window in zone.allLeafWindowsRecursive {
                        ZoneMemory.shared.rememberZone(zoneName, for: window, profile: profile)
                    }
                }
            }
        }
        activeZoneProfile = nil
        let orderedZoneNames = activeZoneDefinitions.map(\.id)
        activeZoneDefinitions = []
        if zoneStateIsGone {
            // Zone-scoped state from the columns is meaningless once the columns are gone.
            // (A rebuild keeps it: the zone preset or focus mode is still in effect.)
            savedZoneWeights = nil
            focusModeZone = nil
            focusedZone = nil
        }
        for zoneName in orderedZoneNames {
            guard let zone = zoneContainers[zoneName] else { continue }
            for child in zone.children {
                child.bind(to: rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            }
            zone.unbindFromParent()
        }
        zoneContainers = [:]
        rootTilingContainer.layout = rootLayout ?? config.defaultRootContainerLayout
        if let saved = savedRootOrientation {
            rootTilingContainer.changeOrientation(saved)
            savedRootOrientation = nil
        }
        // Put the remembered window back on top, so an accordion shows it rather than the last moved
        // window.
        frontWindow?.markAsMostRecentChild()
        telemetryLog("zone.deactivated", payload: compactTelemetry(
            ("monitorName", .string(workspaceMonitorInfo.name)),
            ("monitorRect", telemetryRectValue(workspaceMonitorInfo.rect)),
            ("visibleRect", telemetryRectValue(workspaceMonitorInfo.visibleRect)),
            ("rootLayout", .string(rootTilingContainer.layout.rawValue)),
            ("presetName", telemetryString(previousPresetName)),
            ("workspace", .string(name)),
            ("zoneCount", .int(previousZoneCount))
        ))
    }

    /// Returns the zone name whose horizontal slice contains >50% of the window's area,
    /// or nil if no zone clears that threshold. On an exact tie, returns the leftmost zone.
    @MainActor
    func zoneForWindowRect(_ windowRect: Rect) -> String? {
        let containers = activeZoneDefinitions.compactMap { def in zoneContainers[def.id].map { (def.id, $0) } }
        guard !containers.isEmpty else { return nil }

        let monitorRect = workspaceMonitorInfo.visibleRect
        let effectiveWeight: (String, TilingContainer) -> CGFloat = { [saved = savedZoneWeights] name, container in
            saved?[name] ?? zoneHorizontalWeight(container) ?? 0
        }
        let totalWeight = containers.reduce(0.0) { $0 + effectiveWeight($1.0, $1.1) }
        guard totalWeight > 0 else { return nil }

        var xOffset: CGFloat = monitorRect.minX
        var bestZone: String? = nil
        var bestOverlapArea: CGFloat = -1

        for (name, container) in containers {
            let zoneWidth: CGFloat = monitorRect.width * (effectiveWeight(name, container) / totalWeight)
            let overlapMinX: CGFloat = max(windowRect.minX, xOffset)
            let overlapMaxX: CGFloat = min(windowRect.maxX, xOffset + zoneWidth)
            if overlapMaxX > overlapMinX {
                let overlapArea: CGFloat = (overlapMaxX - overlapMinX) * windowRect.height
                if overlapArea > bestOverlapArea {
                    bestOverlapArea = overlapArea
                    bestZone = name
                }
                // Ties keep the leftmost (already the case since we iterate left→right)
            }
            xOffset += zoneWidth
        }

        let windowArea: CGFloat = windowRect.width * windowRect.height
        guard windowArea > 0, let bestZone, bestOverlapArea / windowArea > 0.5 else { return nil }
        return bestZone
    }

    @MainActor
    func theoreticalZoneRect(for zoneName: String) -> Rect? {
        let containers = activeZoneDefinitions.compactMap { def in zoneContainers[def.id].map { (def.id, $0) } }
        guard containers.count == activeZoneDefinitions.count, !containers.isEmpty else { return nil }

        let monitorRect = workspaceMonitorInfo.visibleRect
        let effectiveWeight: (String, TilingContainer) -> CGFloat = { [saved = savedZoneWeights] name, container in
            saved?[name] ?? zoneHorizontalWeight(container) ?? 0
        }
        let totalWeight = containers.reduce(0.0) { $0 + effectiveWeight($1.0, $1.1) }
        guard totalWeight > 0 else { return nil }

        var xOffset = monitorRect.minX
        for (name, container) in containers {
            let zoneWidth = monitorRect.width * (effectiveWeight(name, container) / totalWeight)
            if name == zoneName {
                return Rect(topLeftX: xOffset, topLeftY: monitorRect.topLeftY, width: zoneWidth, height: monitorRect.height)
            }
            xOffset += zoneWidth
        }
        return nil
    }
}

extension Sequence<MonitorProfile.MonitorEntry> {
    fileprivate var counts: [Element: Int] {
        reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}
