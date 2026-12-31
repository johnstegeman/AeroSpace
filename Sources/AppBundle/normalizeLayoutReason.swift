import Common

@MainActor func normalizeLayoutReason() async throws {
    for workspace in Workspace.all {
        let windows: [Window] = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(workspace: workspace, windows: windows)
    }
    try await _normalizeLayoutReason(workspace: globalFocus.workspace, windows: macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self))
    try await validateStillPopups()
}

@MainActor private func validateStillPopups() async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        let windowLevel = try await popup.getWindowLevel(.cancellable)
        if try await popup.isWindowHeuristic(windowLevel, .cancellable) == .res(true) {
            if case .res = try await popup.relayoutWindow(on: globalFocus.workspace, .cancellable) {
                await runOnWindowDetected(ifConventional: popup)
            }
        }
    }
}

@MainActor private func _normalizeLayoutReason(workspace: Workspace, windows: [Window]) async throws {
    let cm = CancellationMode.cancellable
    let states = try await windows.mapConcurrentlyOnMain(cm) { try await $0.getMacosWindowNativeState(cm) }
    for (window, state) in zip(windows, states) {
        let isMacosFullscreen = state == .nativeFullscreen
        let isMacosMinimized = state == .nativeMinimized
        let isMacosWindowOfHiddenApp = !isMacosFullscreen && !isMacosMinimized &&
            !config.automaticallyUnhideMacosHiddenApps && ((window.app as? MacApp)?.nsApp.isHidden ?? false)
        switch window.layoutReason {
            case .standard:
                guard let parent = window.windowParentCases else { continue }
                switch true {
                    case isMacosFullscreen:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    case isMacosMinimized:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    case isMacosWindowOfHiddenApp:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    default: break
                }
            case .macos(let prevParentKind):
                if !isMacosFullscreen && !isMacosMinimized && !isMacosWindowOfHiddenApp {
                    try await exitMacOsNativeUnconventionalState(window: window, prevParentKind: prevParentKind, workspace: workspace, .cancellable)
                }
        }
    }
}

@MainActor func exitMacOsNativeUnconventionalState(
    window: Window,
    prevParentKind: WindowParentCases.Kind,
    workspace defaultWorkspace: Workspace,
    _ cm: CancellationMode,
) async throws {
    let isRestoringFromMacosMinimize = window.windowParentCases?.kind == .macosMinimizedWindowsContainer
    let rememberedWorkspace = isRestoringFromMacosMinimize ? window.lastMacosMinimizedWorkspaceName : nil
    let workspace = isRestoringFromMacosMinimize
        ? window.macosMinimizeRestoreWorkspace(fallback: defaultWorkspace)
        : defaultWorkspace
    let shouldSyncFocusToRestoredWorkspace =
        isRestoringFromMacosMinimize && isNativeFocusedWindow(window)

    window.layoutReason = .standard
    var relayoutResult: ResOrTimeout<Void> = .res(())
    switch prevParentKind {
        case .floatingWindowsContainer:
            window.bindAsFloatingWindow(to: workspace)
        case .tilingContainer:
            if !workspace.zoneContainers.isEmpty,
               let profile = workspace.activeZoneProfile,
               let zoneName = ZoneMemory.shared.rememberedZone(for: window, profile: profile),
               let zone = workspace.zoneContainers[zoneName]
            {
                window.bind(to: zone, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            } else {
                relayoutResult = try await window.relayoutWindow(on: workspace, cm, forceTile: true)
            }
        case .macosPopupWindowsContainer: // Since the window was minimized/fullscreened it was mistakenly detected as popup. Relayout the window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
        case .macosMinimizedWindowsContainer, .macosScratchpadWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer: // wtf case, should never be possible. But If encounter it, let's just re-layout window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
    }
    if case .timeout = relayoutResult {
        window.layoutReason = .macos(prevParentKind: prevParentKind)
    }
    if isRestoringFromMacosMinimize {
        // Dock restore updates native focus before the window is rebound to its remembered workspace.
        if shouldSyncFocusToRestoredWorkspace {
            _ = window.focusWindow()
        }
        telemetryLog("window.macosMinimizeRestored", payload: compactTelemetry(
            ("windowId", .int(Int(window.windowId.rawId))),
            ("appBundleId", telemetryString(window.app.rawAppBundleId)),
            ("restoreWorkspace", telemetryString(workspace.name)),
            ("fallbackWorkspace", telemetryString(defaultWorkspace.name)),
            ("rememberedWorkspace", telemetryString(rememberedWorkspace)),
            ("usedRememberedWorkspace", .bool(rememberedWorkspace != nil && rememberedWorkspace != defaultWorkspace.name)),
        ))
        window.clearRememberedMacosMinimizedWorkspace()
    }
}
