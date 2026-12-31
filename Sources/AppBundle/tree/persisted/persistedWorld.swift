import AppKit
import Common
import Security

private let persistedWorldUrl = URL(filePath: "/tmp/\(aeroSpaceAppId)-\(unixUserName).world.json")

struct PersistedWorld: AeroAny, Codable, Sendable {
    static let currentVersion = 2

    let version: Int
    let loginSessionId: SecuritySessionId?
    let isDie: Bool
    let monitors: [PersistedMonitor]
    let scratchpad: PersistedScratchpad

    @MainActor init(isDie: Bool) {
        version = Self.currentVersion
        loginSessionId = currentLoginSessionId()
        self.isDie = isDie
        monitors = Monitor.all.map(PersistedMonitor.init)
        // Built synchronously from ScratchpadManager's in-memory state only. No AX reads: quitting
        // restores hidden windows on screen before saving the world, and those temporary frames must
        // not leak into the persisted hidden positions.
        scratchpad = ScratchpadManager.shared.makePersistedScratchpad()
    }
}

private func currentLoginSessionId() -> SecuritySessionId? {
    var sessionId = SecuritySessionId()
    var attrs = SessionAttributeBits()
    return unsafe SessionGetInfo(callerSecuritySession, &sessionId, &attrs) == errSecSuccess ? sessionId : nil
}

struct PersistedMonitor: Codable, Sendable {
    let visibleWorkspace: String
    let topLeftCorner: Point
    let workspaces: [PersistedWorkspace]

    @MainActor init(_ monitor: Monitor) {
        topLeftCorner = monitor.info.rect.topLeftCorner
        workspaces = monitor.getWorkspacesContainerOrCreate().children.map { PersistedWorkspace($0 as! Workspace) }
        visibleWorkspace = monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor).name
    }
}

struct PersistedWorkspace: Codable, Sendable {
    let name: String
    let rootTilingNode: PersistedContainer
    let floatingWindows: [PersistedWindow]
    let macosUnconventionalWindows: [PersistedWindow]
    let mostRecentWindowId: PersistedWindowId?

    @MainActor init(_ workspace: Workspace) {
        name = workspace.name
        mostRecentWindowId = workspace.mostRecentWindowRecursive.flatMap(PersistedWindowId.init)
        rootTilingNode = PersistedContainer(workspace.rootTilingContainer)
        floatingWindows = workspace.floatingWindows.compactMap(PersistedWindow.init)
        macosUnconventionalWindows =
            workspace.macOsNativeHiddenAppsWindowsContainer.children.compactMap { PersistedWindow($0 as! Window) } +
            workspace.macOsNativeFullscreenWindowsContainer.children.compactMap { PersistedWindow($0 as! Window) }
    }
}

enum PersistedTreeNode: Codable, Sendable {
    case container(PersistedContainer)
    case window(PersistedWindow)
}

struct PersistedContainer: Codable, Sendable {
    let children: [PersistedTreeNode]
    let childIndicesInMruOrder: [Int]
    let layout: Layout
    let orientation: Orientation
    let weight: CGFloat

    @MainActor init(_ container: TilingContainer) {
        let persistedChildren: [(node: TreeNode, persisted: PersistedTreeNode)] = container.children.compactMap { child in
            switch child.nodeCases {
                case .window(let w): PersistedWindow(w).map { (child, .window($0)) }
                case .tilingContainer(let c): (child, .container(PersistedContainer(c)))
                case .workspace,
                     .monitor,
                     .workspacesContainer,
                     .floatingWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosScratchpadWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosPopupWindowsContainer:
                    illegalChildParentRelation(child: child, parent: container)
            }
        }
        children = persistedChildren.map(\.persisted)
        childIndicesInMruOrder = container._mruChildren.compactMap { mru in persistedChildren.firstIndex { $0.node === mru } }
        layout = container.layout
        orientation = container.orientation
        weight = getWeightOrNil(container) ?? 1
    }
}

struct PersistedWindow: Codable, Sendable {
    let id: PersistedWindowId
    let weight: CGFloat

    @MainActor init?(_ window: Window) {
        guard let id = PersistedWindowId(window) else { return nil }
        self.id = id
        weight = getWeightOrNil(window) ?? 1
    }
}

struct PersistedWindowId: Codable, Hashable, Sendable {
    let pid: pid_t
    let nativeId: UInt32

    @MainActor init?(_ window: Window) {
        let nativeId = isUnitTest
            ? UInt32(exactly: window.windowId.rawId)
            : window.macAppUnsafe.nativeWindowId(of: window.windowId)
        guard let nativeId else { return nil }
        self.pid = window.app.pid
        self.nativeId = nativeId
    }

    @MainActor var window: Window? {
        isUnitTest
            ? Window.get(byId: OpaqueWindowId(UInt64(nativeId)))?.takeIf { $0.app.pid == pid }
            : Window.get(byNativeId: nativeId, pid: pid)
    }
}

struct PersistedRect: Codable, Sendable {
    let topLeft: Point
    let width: CGFloat
    let height: CGFloat

    init(_ rect: Rect) {
        topLeft = rect.topLeftCorner
        width = rect.width
        height = rect.height
    }

    var rect: Rect {
        Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: width, height: height)
    }
}

struct PersistedScratchpadWindow: Codable, Sendable {
    let id: PersistedWindowId
    /// setupKey -> position for EVERY screen setup the window has a remembered position for.
    let positions: [String: PersistedRect]
}

struct PersistedScratchpad: Codable, Sendable {
    let hiddenWindows: [PersistedScratchpadWindow]
    let memberWindows: [PersistedScratchpadWindow]
    let explicitMemberIds: [PersistedWindowId]
    let excludedWindowIds: [PersistedWindowId]
}

@MainActor private func getWeightOrNil(_ node: TreeNode) -> CGFloat? {
    ((node.parent as? TilingContainer)?.orientation).map { node.getWeight($0) }
}

@MainActor func savePersistedWorld(isDie: Bool) {
    guard let data = try? JSONEncoder().encode(PersistedWorld(isDie: isDie)) else { return }
    try? data.write(to: persistedWorldUrl, options: .atomic)
}

@MainActor func loadPersistedWorld() -> PersistedWorld? {
    guard let data = try? Data(contentsOf: persistedWorldUrl) else { return nil }
    try? FileManager.default.removeItem(at: persistedWorldUrl)
    guard let world = (try? JSONDecoder().decode(PersistedWorld.self, from: data))?.takeIf({ $0.version == PersistedWorld.currentVersion && $0.loginSessionId == currentLoginSessionId() })
    else { return nil }
    if world.isDie && !askToRestorePersistedWorldAfterDie() { return nil }
    return world
}

@MainActor private func askToRestorePersistedWorldAfterDie() -> Bool {
    let alert = NSAlert()
    alert.messageText = "\(aeroSpaceAppName) crashed. Restore the window layout from before the crash?"
    alert.informativeText = "If the crash was caused by the layout, restoring it may cause the crash again."
    alert.addButton(withTitle: "Restore")
    alert.addButton(withTitle: "Don't Restore")
    if #available(macOS 14, *) {
        NSApp.activate()
    } else {
        // Deprecated since #macos14
        NSApp.activate(ignoringOtherApps: true)
    }
    return alert.runModal() == .alertFirstButtonReturn
}

extension PersistedWorld {
    @MainActor func restore() async throws {
        let focusedWindow = globalFocus.windowOrNil
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        let topLeftCornerToMonitorInfo = globalUnsortedMonitorInfos.grouped { $0.rect.topLeftCorner }

        var potentialOrphans: [(workspace: Workspace, windows: [Window])] = []
        for monitor in monitors {
            let monitorInfo = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?.singleOrNil()
            for persistedWorkspace in monitor.workspaces {
                let workspace = Workspace.getOrCreate(byName: persistedWorkspace.name)
                _ = monitorInfo?.bindWorkspace(workspace)
                for persistedWindow in persistedWorkspace.floatingWindows {
                    persistedWindow.id.window?.bindAsFloatingWindow(to: workspace)
                }
                for persistedWindow in persistedWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
                    persistedWindow.id.window?.bindAsFloatingWindow(to: workspace)
                }
                let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
                potentialOrphans.append((workspace, prevRoot.allLeafWindowsRecursive))
                let prevRootIndex = prevRoot.unbindFromParent().index
                // The persisted tree doesn't know about zones: drop the stale zone containers so that they are
                // rebuilt by ensureZoneContainers below
                workspace.zoneContainers = [:]
                workspace.activeZoneDefinitions = []
                workspace.activeZoneProfile = nil
                workspace.savedZoneWeights = nil
                workspace.focusModeZone = nil
                restoreTreeRecursive(persistedWorkspace.rootTilingNode, parent: workspace, index: prevRootIndex)
            }
        }
        for (workspace, windows) in potentialOrphans {
            for window in windows where window.nodeWorkspace == nil {
                _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }
        for monitor in monitors {
            for persistedWorkspace in monitor.workspaces {
                let workspace = Workspace.getOrCreate(byName: persistedWorkspace.name)
                if let mostRecentWindow = persistedWorkspace.mostRecentWindowId?.window, mostRecentWindow.nodeWorkspace == workspace {
                    mostRecentWindow.markAsMostRecentChild()
                }
            }
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .setVisibleWorkspace(Workspace.getOrCreate(byName: monitor.visibleWorkspace))
        }
        for workspace in Workspace.all {
            workspace.ensureZoneContainers(for: workspace.workspaceMonitorInfo, force: true)
        }
        // After the workspaces are restored and before focus is restored: hidden scratchpad
        // windows are not part of any persisted workspace tree, so they are rebound to the global
        // hidden container here.
        await ScratchpadManager.shared.restorePersistedScratchpad(scratchpad)
        if focusedWindow?.focusWindow() != true {
            _ = focusedMonitor.visibleWorkspace.focusWorkspace()
        }
    }
}

@discardableResult
@MainActor
private func restoreTreeRecursive(_ persistedContainer: PersistedContainer, parent: NonLeafTreeNodeObject, index: Int) -> TilingContainer {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: persistedContainer.weight,
        persistedContainer.orientation,
        persistedContainer.layout,
        index: index,
    )
    var restoredChildren: [Int: TreeNode] = [:]
    for (persistedIndex, child) in persistedContainer.children.enumerated() {
        switch child {
            case .window(let w):
                if let window = w.id.window {
                    window.bind(to: container, adaptiveWeight: w.weight, index: INDEX_BIND_LAST)
                    restoredChildren[persistedIndex] = window
                }
            case .container(let c):
                restoredChildren[persistedIndex] = restoreTreeRecursive(c, parent: container, index: INDEX_BIND_LAST)
        }
    }
    for persistedIndex in persistedContainer.childIndicesInMruOrder.reversed() {
        restoredChildren[persistedIndex]?.markAsMostRecentChild()
    }
    return container
}
