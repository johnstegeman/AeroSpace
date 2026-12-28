import Common
import Foundation

struct ZoneSnapshot: Encodable {
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var workspace: String
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var monitorId: Int?
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var monitorName: String
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var zoneId: String
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var layout: String
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var isFocused: Bool
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var windowCount: Int
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var weight: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var normalizedWidth: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var minX: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var maxX: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var width: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var visibleMinX: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var visibleMaxX: Double
    // periphery:ignore - false positive unused warning. The var properties are serialized to JSON
    var visibleWidth: Double

    enum CodingKeys: String, CodingKey {
        case workspace
        case monitorId = "monitor-id"
        case monitorName = "monitor-name"
        case zoneId = "zone-id"
        case layout
        case isFocused = "is-focused"
        case windowCount = "window-count"
        case weight
        case normalizedWidth = "normalized-width"
        case minX = "min-x"
        case maxX = "max-x"
        case width
        case visibleMinX = "visible-min-x"
        case visibleMaxX = "visible-max-x"
        case visibleWidth = "visible-width"
    }
}

struct ListZonesCommand: Command {
    let args: ListZonesCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        let workspace = globalFocus.workspace
        let snapshots = snapshotZones(in: workspace)
        return switch true {
            case args.outputOnlyCount:
                .succ(io.out("\(snapshots.count)"))
            default:
                switch JSONEncoder.aeroSpaceDefault.encodeToString(snapshots) {
                    case .some(let json): .succ(io.out(json))
                    case .none: .fail(io.err("Can't encode zone snapshots to JSON"))
                }
        }
    }
}

@MainActor
func activeZoneName(in workspace: Workspace) -> String? {
    if globalFocus.workspace === workspace,
       let window = globalFocus.windowOrNil,
       let zoneName = zoneName(for: window, in: workspace)
    {
        zoneName
    } else {
        workspace.focusedZone
    }
}

@MainActor
func zoneName(for window: Window, in workspace: Workspace? = nil) -> String? {
    let workspace = workspace ?? window.nodeWorkspace
    guard let workspace,
          let zoneContainer = window.parents.first(where: { ($0 as? TilingContainer)?.isZoneContainer == true }) as? TilingContainer
    else { return nil }
    return workspace.zoneContainers.first { $0.value === zoneContainer }?.key
}

@MainActor
func snapshotZones(in workspace: Workspace) -> [ZoneSnapshot] {
    let activeZoneName = activeZoneName(in: workspace)
    let monitor = workspace.workspaceMonitorInfo
    let visibleRect = monitor.visibleRect
    return workspace.activeZoneDefinitions.compactMap { def in
        let zoneName = def.id
        guard let zone = workspace.zoneContainers[zoneName] else { return nil }
        let zoneRect = zone.lastAppliedLayoutPhysicalRect
            ?? workspace.theoreticalZoneRect(for: zoneName)
            ?? Rect(topLeftX: visibleRect.topLeftX, topLeftY: visibleRect.topLeftY, width: 0, height: visibleRect.height)
        return ZoneSnapshot(
            workspace: workspace.name,
            monitorId: monitor.monitorId_oneBased,
            monitorName: monitor.name,
            zoneId: zoneName,
            layout: zoneLayoutString(zone),
            isFocused: activeZoneName == zoneName,
            windowCount: zone.allLeafWindowsRecursive.count,
            weight: Double(zoneHorizontalWeight(zone) ?? 0),
            normalizedWidth: visibleRect.width > 0 ? Double(zoneRect.width / visibleRect.width) : 0,
            minX: Double(zoneRect.minX),
            maxX: Double(zoneRect.maxX),
            width: Double(zoneRect.width),
            visibleMinX: Double(visibleRect.minX),
            visibleMaxX: Double(visibleRect.maxX),
            visibleWidth: Double(visibleRect.width),
        )
    }
}

extension ZoneSnapshot {
    var telemetryValue: TelemetryValue {
        var payload: [String: TelemetryValue] = [
            "isFocused": .bool(isFocused),
            "layout": .string(layout),
            "maxX": .double(maxX),
            "minX": .double(minX),
            "monitorName": .string(monitorName),
            "normalizedWidth": .double(normalizedWidth),
            "visibleMaxX": .double(visibleMaxX),
            "visibleMinX": .double(visibleMinX),
            "visibleWidth": .double(visibleWidth),
            "weight": .double(weight),
            "width": .double(width),
            "windowCount": .int(windowCount),
            "workspace": .string(workspace),
            "zoneId": .string(zoneId),
        ]
        if let monitorId {
            payload["monitorId"] = .int(monitorId)
        }
        return .object(payload)
    }
}

@MainActor
func logZoneSnapshotTelemetry(in workspace: Workspace, reason: String) {
    let monitor = workspace.workspaceMonitorInfo
    let activeZoneDefinitions: [TelemetryValue] = workspace.activeZoneDefinitions.map { def in
        .object([
            "configuredWidth": .double(def.width),
            "id": .string(def.id),
            "layout": .string(def.layout.rawValue),
        ])
    }
    let savedZoneWeights = workspace.savedZoneWeights.map {
        TelemetryValue.object($0.mapValues { .double(Double($0)) })
    }
    telemetryLog("workspace.zoneSnapshot", payload: compactTelemetry(
        ("reason", .string(reason)),
        ("workspace", .string(workspace.name)),
        ("monitorName", .string(monitor.name)),
        ("monitorRect", telemetryRect(monitor.rect)),
        ("visibleRect", telemetryRect(monitor.visibleRect)),
        ("presetName", telemetryString(activeZonePresetName)),
        ("focusModeZone", telemetryString(workspace.focusModeZone)),
        ("savedZoneWeights", savedZoneWeights),
        ("activeZoneDefinitions", .array(activeZoneDefinitions)),
        ("zones", .array(snapshotZones(in: workspace).map(\.telemetryValue)))
    ))
}

private func telemetryRect(_ rect: Rect) -> TelemetryValue {
    .object([
        "height": .double(Double(rect.height)),
        "maxX": .double(Double(rect.maxX)),
        "maxY": .double(Double(rect.maxY)),
        "minX": .double(Double(rect.minX)),
        "minY": .double(Double(rect.minY)),
        "width": .double(Double(rect.width)),
    ])
}

func zoneLayoutString(_ container: TilingContainer) -> String {
    switch (container.layout, container.orientation) {
        case (.tiles, .h): LayoutCmdArgs.LayoutDescription.h_tiles.rawValue
        case (.tiles, .v): LayoutCmdArgs.LayoutDescription.v_tiles.rawValue
        case (.accordion, .h): LayoutCmdArgs.LayoutDescription.h_accordion.rawValue
        case (.accordion, .v): LayoutCmdArgs.LayoutDescription.v_accordion.rawValue
        case (.stack, _): LayoutCmdArgs.LayoutDescription.stack.rawValue
    }
}
