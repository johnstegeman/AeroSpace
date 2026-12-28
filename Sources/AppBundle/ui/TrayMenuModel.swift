import AppKit
import Common

public final class TrayMenuModel: ObservableObject {
    @MainActor public static let shared = TrayMenuModel()

    private init() {}

    @Published var trayText: String = ""
    @Published var trayItems: [TrayItem] = []
    /// Is "layouting" enabled
    @Published var isEnabled: Bool = true
    @Published var workspaces: [WorkspaceViewModel] = []
    @Published var experimentalUISettings: ExperimentalUISettings = ExperimentalUISettings()
    @Published var sponsorshipMessage: String = sponsorshipPrompts.randomElement().orDie()
    @Published var lastReloadConfigContainedWarnings: Bool = false
    @Published var isAxApiDisabled: Bool = false
    var hasWarnings: Bool { lastReloadConfigContainedWarnings || isAxApiDisabled }
    @Published var axPermissionStatus: AxPermissionStatus = .waitingWithPrompt {
        didSet { axPermissionStatusPoll?.cancel() }
    }
    var axPermissionStatusPoll: Task<Void, Never>? = nil
}

enum AxPermissionStatus: Equatable {
    case granted
    case waiting
    case waitingWithPrompt
}

@MainActor func updateTrayText() {
    let sortedMonitors = globalSortedMonitorInfos
    let focus = globalFocus
    let zoneIndicator: String = {
        let zoneContainers = globalFocus.workspace.zoneContainers
        guard !zoneContainers.isEmpty else { return "" }
        let activeZoneName: String? = if let window = globalFocus.windowOrNil,
                                         let container = window.parents.first(where: { ($0 as? TilingContainer)?.isZoneContainer == true }) as? TilingContainer
        {
            zoneContainers.first { $0.value === container }?.key
        } else {
            globalFocus.workspace.focusedZone
        }
        let parts = globalFocus.workspace.activeZoneDefinitions.compactMap { def -> String? in
            guard zoneContainers[def.id] != nil else { return nil }
            return activeZoneName == def.id ? "[\(def.id)]" : def.id
        }
        return parts.isEmpty ? "" : " : " + parts.joined(separator: " ")
    }()
    TrayMenuModel.shared.trayText = (activeMode?.takeIf { $0 != mainModeId }?.first.map { "(\($0.uppercased())) " } ?? "") +
        sortedMonitors
        .lazy
        .map {
            let hasFullscreenWindows = $0.visibleWorkspace.allLeafWindowsRecursive.contains { $0.isFullscreen }
            let visibleWorkspaceName = hasFullscreenWindows ? "[\($0.visibleWorkspace.name)]" : $0.visibleWorkspace.name
            let prefix = ($0.visibleWorkspace == globalFocus.workspace && sortedMonitors.count > 1 ? "*" : "")
            let suffix = $0.visibleWorkspace == globalFocus.workspace ? zoneIndicator : ""
            return prefix + visibleWorkspaceName + suffix
        }
        .joined(separator: " │ ")
    TrayMenuModel.shared.workspaces = Workspace.all.map {
        let apps = $0.allLeafWindowsRecursive.map { $0.app.name?.takeIf { !$0.isEmpty } }.filterNotNil().toSet()
        let dash = " - "
        let suffix = switch true {
            case !apps.isEmpty: dash + apps.sorted().joinTruncating(separator: ", ", length: 25)
            case $0.isVisible: dash + $0.workspaceMonitorInfo.name
            default: ""
        }
        let hasFullscreenWindows = $0.allLeafWindowsRecursive.contains { $0.isFullscreen }
        return WorkspaceViewModel(
            name: $0.name,
            suffix: suffix,
            isFocused: globalFocus.workspace == $0,
            isEffectivelyEmpty: $0.isEffectivelyEmpty,
            isVisible: $0.isVisible,
            hasFullscreenWindows: hasFullscreenWindows,
        )
    }
    var items = sortedMonitors.map {
        let hasFullscreenWindows = $0.visibleWorkspace.allLeafWindowsRecursive.contains { $0.isFullscreen }
        return TrayItem(
            type: .workspace,
            name: $0.visibleWorkspace.name,
            isActive: $0.visibleWorkspace == globalFocus.workspace,
            hasFullscreenWindows: hasFullscreenWindows,
        )
    }
    let mode = activeMode?.takeIf { $0 != mainModeId }?.first.map {
        TrayItem(type: .mode, name: $0.uppercased(), isActive: true, hasFullscreenWindows: false)
    }
    if let mode {
        items.insert(mode, at: 0)
    }
    let zoneContainers = globalFocus.workspace.zoneContainers
    if !zoneContainers.isEmpty {
        let activeZoneName: String? = if let window = globalFocus.windowOrNil,
                                         let container = window.parents.first(where: { ($0 as? TilingContainer)?.isZoneContainer == true }) as? TilingContainer
        {
            zoneContainers.first { $0.value === container }?.key
        } else {
            globalFocus.workspace.focusedZone
        }
        for def in globalFocus.workspace.activeZoneDefinitions {
            guard zoneContainers[def.id] != nil else { continue }
            items.append(TrayItem(
                type: .zone,
                name: def.id,
                isActive: activeZoneName == def.id,
                hasFullscreenWindows: false,
            ))
        }
    }
    TrayMenuModel.shared.trayItems = items
}

struct WorkspaceViewModel: Hashable {
    let name: String
    let suffix: String
    let isFocused: Bool
    let isEffectivelyEmpty: Bool
    let isVisible: Bool
    let hasFullscreenWindows: Bool
}

enum TrayItemType: String, Hashable {
    case mode
    case workspace
    case zone
}

private let validLetters = "A" ... "Z"

struct TrayItem: Hashable, Identifiable {
    let type: TrayItemType
    let name: String
    let isActive: Bool
    let hasFullscreenWindows: Bool
    var systemImageName: String? {
        // System image type is only valid for numbers 0 to 50 and single capital char workspace name
        switch Int(name) {
            case let number?: if !(0 ... 50).contains(number) { return nil }
            case nil where name.count == 1: if !validLetters.contains(name) { return nil }
            default: return nil
        }
        let lowercasedName = name.lowercased()
        return switch type {
            case .mode: "\(lowercasedName).circle"
            case .workspace where isActive, .zone where isActive: "\(lowercasedName).square.fill"
            case .workspace, .zone: "\(lowercasedName).square"
        }
    }
    var id: String {
        return type.rawValue + name
    }
}
