@testable import AppBundle
import Common
import XCTest

@MainActor final class ScratchpadRemoveHideAllTest: XCTestCase {
    private let slackBundleId = "com.tinyspeck.slackmacgap"
    private let granolaBundleId = "com.granola.app"
    private let textEditBundleId = "com.apple.TextEdit"

    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-remove-hideall-\(UUID().uuidString).json"))
        )
    }

    private func runScratchpad(_ raw: String) async -> BinaryExitCode {
        let command = parseSingleCommand(raw) as! ScratchpadCommand
        return await command.run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
    }

    private func rectIsInside(_ rect: Rect, _ container: Rect) -> Bool {
        rect.minX >= container.minX && rect.maxX <= container.maxX &&
            rect.minY >= container.minY && rect.maxY <= container.maxY
    }

    func testRemoveClearsExplicitFlagAndLeavesVisible() async throws {
        config.scratchpad.appIds = []
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let rect = Rect(topLeftX: 100, topLeftY: 80, width: 400, height: 300)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared

        XCTAssertTrue(w.focusWindow())
        let r1 = await runScratchpad("scratchpad move")
        XCTAssertEqual(r1.rawValue, 0)
        XCTAssertTrue(manager.explicitMemberIds.contains(w.windowId))
        XCTAssertTrue(manager.isHidden(w))

        let r2 = await runScratchpad("scratchpad show \(textEditBundleId)")

        XCTAssertEqual(r2.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w))
        XCTAssertTrue(w.focusWindow())

        let r3 = await runScratchpad("scratchpad remove")

        XCTAssertEqual(r3.rawValue, 0)
        XCTAssertFalse(manager.explicitMemberIds.contains(w.windowId))
        XCTAssertFalse(manager.isHidden(w))
        XCTAssertTrue(w.isFloating)
        XCTAssertEqual(manager.actableMembers(forApp: textEditBundleId), [])
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(frame, rect)
    }

    func testRemoveListedWindowExcludesForWindowLifetime() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let rect = Rect(topLeftX: 120, topLeftY: 100, width: 500, height: 400)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared

        XCTAssertTrue(w.focusWindow())
        let r4 = await runScratchpad("scratchpad remove")
        XCTAssertEqual(r4.rawValue, 0)
        XCTAssertTrue(manager.excludedWindowIds.contains(w.windowId))
        XCTAssertEqual(manager.actableMembers(forApp: slackBundleId), [])
        XCTAssertFalse(manager.isHidden(w))
        XCTAssertTrue(w.isFloating)
        let wFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(wFrame, rect)

        // Toggle ignores the excluded window and leaves it visible.
        _ = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertFalse(manager.isHidden(w))
        let wFrameAfterToggle = try await w.getAxRect(.cancellable)
        XCTAssertEqual(wFrameAfterToggle, rect)
    }

    func testRemoveThenMoveReaddsMember() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let rect = Rect(topLeftX: 200, topLeftY: 150, width: 600, height: 400)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared

        XCTAssertTrue(w.focusWindow())
        let r5 = await runScratchpad("scratchpad remove")
        XCTAssertEqual(r5.rawValue, 0)
        XCTAssertTrue(manager.excludedWindowIds.contains(w.windowId))

        XCTAssertTrue(w.focusWindow())
        let r6 = await runScratchpad("scratchpad move")
        XCTAssertEqual(r6.rawValue, 0)
        XCTAssertFalse(manager.excludedWindowIds.contains(w.windowId))
        XCTAssertTrue(manager.explicitMemberIds.contains(w.windowId))
        XCTAssertTrue(manager.isHidden(w))

        let r7 = await runScratchpad("scratchpad show \(slackBundleId)")

        XCTAssertEqual(r7.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w))
        XCTAssertTrue(manager.actableMembers(forApp: slackBundleId).contains(w))
        let wFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(wFrame, rect)
    }

    func testHideAllHidesOnlyShownMembersWithoutAdding() async throws {
        config.scratchpad.appIds = [slackBundleId, granolaBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let granola = TestApp(bundleId: granolaBundleId)
        let textEdit = TestApp(bundleId: textEditBundleId)
        let slackRect = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let textEditRect = Rect(topLeftX: 700, topLeftY: 200, width: 350, height: 250)
        let slackWindow = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: slackRect)
        let granolaWindow = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: granola, rect: Rect(topLeftX: 500, topLeftY: 300, width: 300, height: 200))
        let textEditWindow = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: textEdit, rect: textEditRect)
        let tiled = TestWindow.new(id: 4, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))
        defer {
            for w in [slackWindow, granolaWindow, textEditWindow, tiled] where w.isBound { w.unbindFromParent() }
        }
        let manager = ScratchpadManager.shared
        let hidGranola = await manager.hideMember(granolaWindow, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidGranola)
        // hideMember records the visible rect's size as lastFloatingSize for later fallbacks.
        XCTAssertEqual(granolaWindow.lastFloatingSize, CGSize(width: 300, height: 200))
        manager.explicitMemberIds.insert(textEditWindow.windowId)
        XCTAssertTrue(slackWindow.focusWindow())

        let r8 = await runScratchpad("scratchpad hide --all")

        XCTAssertEqual(r8.rawValue, 0)
        XCTAssertTrue(manager.isHidden(slackWindow))
        XCTAssertTrue(manager.isHidden(textEditWindow))
        XCTAssertTrue(manager.isHidden(granolaWindow))
        XCTAssertFalse(manager.isHidden(tiled))
        XCTAssertTrue(tiled.parent is TilingContainer)
        XCTAssertFalse(manager.hiddenWindowIds.contains(tiled.windowId))
        XCTAssertEqual(manager.explicitMemberIds, [textEditWindow.windowId])

        let focused = try XCTUnwrap(globalFocus.windowOrNil)
        XCTAssertNotEqual(focused.windowId, slackWindow.windowId)
        XCTAssertNotEqual(focused.windowId, textEditWindow.windowId)
        XCTAssertFalse(manager.isHidden(focused))

        let monitor = FakeMonitor.ultrawide
        let slackParked = try await slackWindow.getAxRect(.cancellable)
        let textEditParked = try await textEditWindow.getAxRect(.cancellable)
        XCTAssertEqual(slackParked?.topLeftCorner, manager.parkOrigin(for: slackWindow, monitor: monitor, monitors: [monitor], size: slackRect.size))
        XCTAssertEqual(textEditParked?.topLeftCorner, manager.parkOrigin(for: textEditWindow, monitor: monitor, monitors: [monitor], size: textEditRect.size))
        XCTAssertFalse(rectIsInside(try XCTUnwrap(slackParked), monitor.visibleRect))
        XCTAssertFalse(rectIsInside(try XCTUnwrap(textEditParked), monitor.visibleRect))
    }

    func testRemoveTiledListedWindowDoesNotExcludeIt() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let tiled = TestWindow.new(id: 1, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 400, height: 300))
        defer { if tiled.isBound { tiled.unbindFromParent() } }
        let manager = ScratchpadManager.shared

        XCTAssertTrue(tiled.focusWindow())
        let result = await runScratchpad("scratchpad remove")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(manager.excludedWindowIds.contains(tiled.windowId))
        XCTAssertFalse(manager.isHidden(tiled))
        XCTAssertTrue(tiled.parent is TilingContainer)

        // Floating the window later makes it a normal listed-app member.
        tiled.bindAsFloatingWindow(to: ws)
        XCTAssertTrue(manager.isMember(tiled))
        XCTAssertTrue(manager.actableMembers(forApp: slackBundleId).contains(tiled))
    }

    func testRemoveFailsWithNoFocusedWindow() async throws {
        config.scratchpad.appIds = []
        let r9 = await runScratchpad("scratchpad remove")
        XCTAssertNotEqual(r9.rawValue, 0)
    }

    func testHideAllOnNonFocusedWorkspaceDoesNotCaptureParkingRect() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let focusedWs = Workspace.getOrCreate(byName: "focused-hideall")
        let otherWs = Workspace.getOrCreate(byName: "other-hideall")
        XCTAssertTrue(focusedWs.focusWorkspace())
        let slack = TestApp(bundleId: slackBundleId)
        let originalRect = Rect(topLeftX: 200, topLeftY: 150, width: 600, height: 400)
        let cornerRect = Rect(topLeftX: 3439, topLeftY: 1439, width: 600, height: 400)
        let w = TestWindow.new(id: 1, parent: otherWs.floatingWindowsContainer, app: slack, rect: originalRect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let setupKey = manager.currentSetupKey()
        manager.recordUserMove(of: w, rect: originalRect)
        let monitorKey = FakeMonitor.ultrawide.rect.topLeftCorner
        let storedBefore = try XCTUnwrap(manager.store.saved(
            bundleId: slackBundleId,
            setupKey: setupKey,
            monitorTopLeft: monitorKey,
        ))
        XCTAssertEqual(storedBefore.rect, originalRect)

        // layoutWorkspaces() parks windows of invisible workspaces at the hideInCorner corner.
        w.setRectForTest(cornerRect)
        w.isHiddenInCornerForTests = true
        w.lastFloatingSize = originalRect.size

        let hideResult = await runScratchpad("scratchpad hide --all")

        XCTAssertEqual(hideResult.rawValue, 0)
        XCTAssertTrue(manager.isHidden(w))
        XCTAssertFalse(w.isHiddenInCorner)
        // The corner rect was not captured as the position; the remembered entries are untouched.
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], originalRect)
        XCTAssertEqual(
            manager.store.saved(bundleId: slackBundleId, setupKey: setupKey, monitorTopLeft: monitorKey),
            storedBefore,
        )

        let showResult = await runScratchpad("scratchpad show \(slackBundleId)")

        XCTAssertEqual(showResult.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w))
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(frame, originalRect)
        XCTAssertEqual(
            manager.store.saved(bundleId: slackBundleId, setupKey: setupKey, monitorTopLeft: monitorKey),
            storedBefore,
        )
    }

    func testHideAllWithNothingShownDoesNotMoveFocus() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let emptyWs = Workspace.getOrCreate(byName: "empty-hide-all")
        XCTAssertTrue(emptyWs.focusWorkspace())
        XCTAssertNil(globalFocus.windowOrNil)
        let manager = ScratchpadManager.shared
        var finderCalled = false
        manager.activateFinderForTests = { finderCalled = true }

        let result = await runScratchpad("scratchpad hide --all")

        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(finderCalled)
    }
}
