@MainActor
func normalizeLayoutReason() async throws {
    for workspace in Workspace.all {
        let windows: [Window] = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(workspace: workspace, windows: windows)
    }
    try await _normalizeLayoutReason(workspace: focus.workspace, windows: macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self))
    try await validateStillPopups()
}

@MainActor
private func validateStillPopups() async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        let windowLevel = getWindowLevel(for: popup.windowId)
        if try await popup.isWindowHeuristic(windowLevel) {
            try await popup.relayoutWindow(on: focus.workspace)
            try await tryOnWindowDetected(popup)
        }
    }
}

@MainActor
private func _normalizeLayoutReason(workspace: Workspace, windows: [Window]) async throws {
    for window in windows {
        let isMacosFullscreen = try await window.isMacosFullscreen
        let isMacosMinimized = try await (!isMacosFullscreen).andAsync { @MainActor @Sendable in try await window.isMacosMinimized }
        let isMacosWindowOfHiddenApp = !isMacosFullscreen && !isMacosMinimized &&
            !config.automaticallyUnhideMacosHiddenApps && window.macAppUnsafe.nsApp.isHidden
        switch window.layoutReason {
            case .standard:
                guard let parent = window.parent else { continue }
                switch true {
                    case isMacosFullscreen:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                case isMacosMinimized:
                    window.layoutReason = .macos(prevParentKind: parent.kind)
                    // Startup only has guessed placement for dock-minimized windows, so don't persist it.
                    if !isStartup {
                        window.rememberWorkspaceBeforeMacosMinimize()
                    }
                    window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    case isMacosWindowOfHiddenApp:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    default: break
                }
            case .macos(let prevParentKind):
                if !isMacosFullscreen && !isMacosMinimized && !isMacosWindowOfHiddenApp {
                    try await exitMacOsNativeUnconventionalState(window: window, prevParentKind: prevParentKind, workspace: workspace)
                }
        }
    }
}

@MainActor
func exitMacOsNativeUnconventionalState(window: Window, prevParentKind: NonLeafTreeNodeKind, workspace defaultWorkspace: Workspace) async throws {
    let isRestoringFromMacosMinimize = window.parent?.kind == .macosMinimizedWindowsContainer
    let rememberedWorkspace = isRestoringFromMacosMinimize ? window.lastMacosMinimizedWorkspaceName : nil
    let workspace = isRestoringFromMacosMinimize
        ? window.macosMinimizeRestoreWorkspace(fallback: defaultWorkspace)
        : defaultWorkspace
    let shouldSyncFocusToRestoredWorkspace =
        isRestoringFromMacosMinimize && isNativeFocusedWindow(window)

    window.layoutReason = .standard
    switch prevParentKind {
    case .workspace:
        window.bindAsFloatingWindow(to: workspace)
        case .tilingContainer:
            if !workspace.zoneContainers.isEmpty,
               let profile = workspace.activeZoneProfile,
               let zoneName = ZoneMemory.shared.rememberedZone(for: window, profile: profile),
               let zone = workspace.zoneContainers[zoneName]
            {
                window.bind(to: zone, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            } else {
                try await window.relayoutWindow(on: workspace, forceTile: true)
            }
    case .macosPopupWindowsContainer: // Since the window was minimized/fullscreened it was mistakenly detected as popup. Relayout the window
        try await window.relayoutWindow(on: workspace)
    case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer: // wtf case, should never be possible. But If encounter it, let's just re-layout window
        try await window.relayoutWindow(on: workspace)
    }

    if isRestoringFromMacosMinimize {
        // Dock restore updates native focus before the window is rebound to its remembered workspace.
        if shouldSyncFocusToRestoredWorkspace {
            _ = window.focusWindow()
        }
        telemetryLog("window.macosMinimizeRestored", payload: compactTelemetry(
            ("windowId", .int(Int(window.windowId))),
            ("appBundleId", telemetryString(window.app.rawAppBundleId)),
            ("restoreWorkspace", telemetryString(workspace.name)),
            ("fallbackWorkspace", telemetryString(defaultWorkspace.name)),
            ("rememberedWorkspace", telemetryString(rememberedWorkspace)),
            ("usedRememberedWorkspace", .bool(rememberedWorkspace != nil && rememberedWorkspace != defaultWorkspace.name)),
        ))
        window.clearRememberedMacosMinimizedWorkspace()
    }
}
