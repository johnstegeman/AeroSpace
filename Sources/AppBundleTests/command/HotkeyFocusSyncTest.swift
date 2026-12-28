@testable import AppBundle
import Common
import XCTest
import Testing

@MainActor
final class HotkeyFocusSyncTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
    }

    func testDockRestoreReturnsWindowToRememberedWorkspace() async throws {
        let sourceWorkspace = Workspace.getOrCreate(byName: "P")
        let currentWorkspace = Workspace.getOrCreate(byName: "1")

        config.automaticallyUnhideMacosHiddenApps = true
        sourceWorkspace.ensureZoneContainers(for: FakeMonitor.ultrawide)
        XCTAssertTrue(FakeMonitor.ultrawide.setVisibleWorkspace(currentWorkspace))
        XCTAssertTrue(currentWorkspace.focusWorkspace())

        let sourceZone = try XCTUnwrap(sourceWorkspace.zoneContainers["center"])
        let restoredFromDock = TestWindow.new(id: 1, parent: sourceZone)
        restoredFromDock.layoutReason = .macos(prevParentKind: .tilingContainer)
        restoredFromDock.rememberWorkspaceBeforeMacosMinimize()
        restoredFromDock.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        XCTAssertTrue(restoredFromDock.parent === macosMinimizedWindowsContainer)
        XCTAssertTrue(globalFocus.workspace === currentWorkspace)

        restoredFromDock.nativeFocus()
        updateFocusCache(try await getNativeFocusedWindow(.cancellable))

        try await normalizeLayoutReason()

        XCTAssertTrue(restoredFromDock.nodeWorkspace === sourceWorkspace)
        XCTAssertFalse(restoredFromDock.nodeWorkspace === currentWorkspace)
        XCTAssertEqual(globalFocus.windowOrNil?.windowId, restoredFromDock.windowId)
        XCTAssertTrue(globalFocus.workspace === sourceWorkspace)
        XCTAssertTrue(FakeMonitor.ultrawide.activeWorkspace === sourceWorkspace)
    }

    func testStartupDockRestoreFallsBackToCurrentWorkspaceWhenWorkspaceIsUnknown() async throws {
        let sourceWorkspace = Workspace.getOrCreate(byName: "P")
        let currentWorkspace = Workspace.getOrCreate(byName: "1")

        config.automaticallyUnhideMacosHiddenApps = true
        sourceWorkspace.ensureZoneContainers(for: FakeMonitor.ultrawide)
        XCTAssertTrue(FakeMonitor.ultrawide.setVisibleWorkspace(currentWorkspace))
        XCTAssertTrue(currentWorkspace.focusWorkspace())

        let sourceZone = try XCTUnwrap(sourceWorkspace.zoneContainers["center"])
        let restoredFromDock = TestWindow.new(id: 1, parent: sourceZone)
        restoredFromDock.isMacosMinimizedForTests = true

        try await $refreshSessionEvent.withValue(.startup) {
            try await normalizeLayoutReason()
        }

        // Startup does not know which workspace the window came from, so it stays minimized
        XCTAssertNil(restoredFromDock.lastMacosMinimizedWorkspaceName)

        restoredFromDock.isMacosMinimizedForTests = false
        try await normalizeLayoutReason()

        XCTAssertTrue(restoredFromDock.nodeWorkspace === currentWorkspace)
        XCTAssertFalse(restoredFromDock.nodeWorkspace === sourceWorkspace)
    }
}
