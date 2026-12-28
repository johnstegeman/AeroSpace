@testable import AppBundle
import Common
import XCTest

@MainActor
final class HotkeyFocusSyncTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
    }

    func testHotkeyMoveNodeToWorkspaceUsesNativeFocusedFloatingWindow() async throws {
        let sourceWorkspace = Workspace.getOrCreate(byName: "P")
        let targetWorkspace = Workspace.getOrCreate(byName: "1")
        sourceWorkspace.ensureZoneContainers(for: FakeMonitor.ultrawide)

        let previousFocused = TestWindow.new(
            id: 1,
            parent: sourceWorkspace.zoneContainers["center"].orDie(),
        )
        let restoredFromDock = TestWindow.new(
            id: 2,
            parent: sourceWorkspace,
        )
        XCTAssertTrue(previousFocused.focusWindow())

        // Simulate the dock restore updating macOS native focus without AeroSpace's cached focus yet.
        restoredFromDock.nativeFocus()
        XCTAssertEqual(focus.windowOrNil?.windowId, previousFocused.windowId)

        let commands: [any Command] = [
            MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "1")),
        ]
        let result = try await commands.runCmdSeq(
            .defaultEnv.with(\.commandSource, .hotkey),
            .emptyStdin,
        )

        XCTAssertEqual(result.exitCode.rawValue, 0)
        XCTAssertTrue(restoredFromDock.parent === targetWorkspace)
        XCTAssertTrue(previousFocused.nodeWorkspace === sourceWorkspace)
    }

    func testDockRestoreReturnsWindowToRememberedWorkspace() async throws {
        let sourceWorkspace = Workspace.getOrCreate(byName: "P")
        let currentWorkspace = Workspace.getOrCreate(byName: "1")

        config.automaticallyUnhideMacosHiddenApps = true
        sourceWorkspace.ensureZoneContainers(for: FakeMonitor.ultrawide)
        XCTAssertTrue(FakeMonitor.ultrawide.setActiveWorkspace(currentWorkspace))
        XCTAssertTrue(currentWorkspace.focusWorkspace())

        let sourceZone = try XCTUnwrap(sourceWorkspace.zoneContainers["center"])
        let restoredFromDock = TestWindow.new(id: 1, parent: sourceZone)
        restoredFromDock.layoutReason = .macos(prevParentKind: sourceZone.kind)
        restoredFromDock.rememberWorkspaceBeforeMacosMinimize()
        restoredFromDock.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        XCTAssertTrue(restoredFromDock.parent === macosMinimizedWindowsContainer)
        XCTAssertTrue(focus.workspace === currentWorkspace)

        restoredFromDock.nativeFocus()
        updateFocusCache(try await getNativeFocusedWindow())

        try await normalizeLayoutReason()

        XCTAssertTrue(restoredFromDock.nodeWorkspace === sourceWorkspace)
        XCTAssertFalse(restoredFromDock.nodeWorkspace === currentWorkspace)
        XCTAssertEqual(focus.windowOrNil?.windowId, restoredFromDock.windowId)
        XCTAssertTrue(focus.workspace === sourceWorkspace)
        XCTAssertTrue(FakeMonitor.ultrawide.activeWorkspace === sourceWorkspace)
    }

    func testStartupDockRestoreFallsBackToCurrentWorkspaceWhenWorkspaceIsUnknown() async throws {
        let sourceWorkspace = Workspace.getOrCreate(byName: "P")
        let currentWorkspace = Workspace.getOrCreate(byName: "1")

        config.automaticallyUnhideMacosHiddenApps = true
        sourceWorkspace.ensureZoneContainers(for: FakeMonitor.ultrawide)
        XCTAssertTrue(FakeMonitor.ultrawide.setActiveWorkspace(currentWorkspace))
        XCTAssertTrue(currentWorkspace.focusWorkspace())

        let sourceZone = try XCTUnwrap(sourceWorkspace.zoneContainers["center"])
        let restoredFromDock = TestWindow.new(id: 1, parent: sourceZone)
        restoredFromDock.isMacosMinimizedForTests = true

        try await $_isStartup.withValue(true) {
            try await normalizeLayoutReason()
        }

        XCTAssertTrue(restoredFromDock.parent === macosMinimizedWindowsContainer)
        XCTAssertNil(restoredFromDock.lastMacosMinimizedWorkspaceName)

        restoredFromDock.isMacosMinimizedForTests = false
        try await normalizeLayoutReason()

        XCTAssertTrue(restoredFromDock.nodeWorkspace === currentWorkspace)
        XCTAssertFalse(restoredFromDock.nodeWorkspace === sourceWorkspace)
    }
}
