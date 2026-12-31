@testable import AppBundle
import Common
import XCTest

@MainActor final class ScratchpadShowToggleTest: XCTestCase {
    private let slackBundleId = "com.tinyspeck.slackmacgap"
    private let granolaBundleId = "com.granola.app"

    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-show-toggle-\(UUID().uuidString).json"))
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

    func testShowRestoresPerWindowPositionsNoCascade() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let r1 = Rect(topLeftX: 100, topLeftY: 120, width: 800, height: 600)
        let r2 = Rect(topLeftX: 1200, topLeftY: 300, width: 700, height: 500)
        let w1 = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: r1)
        let w2 = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: r2)
        defer { for w in [w1, w2] where w.isBound { w.unbindFromParent() } }
        let moved = await runScratchpad("scratchpad move \(slackBundleId)")
        XCTAssertEqual(moved.rawValue, 0)
        let manager = ScratchpadManager.shared
        XCTAssertTrue(manager.isHidden(w1) && manager.isHidden(w2))

        let shown = await runScratchpad("scratchpad show \(slackBundleId)")
        XCTAssertEqual(shown.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w1))
        XCTAssertFalse(manager.isHidden(w2))
        XCTAssertTrue(w1.nodeWorkspace === ws)
        XCTAssertTrue(w2.nodeWorkspace === ws)
        let f1 = try await w1.getAxRect(.cancellable)
        let f2 = try await w2.getAxRect(.cancellable)
        XCTAssertEqual(f1, r1)
        XCTAssertEqual(f2, r2)
        XCTAssertTrue(globalFocus.windowOrNil === w1 || globalFocus.windowOrNil === w2)
    }

    func testToggleStateMachine() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let other = TestApp(bundleId: "com.apple.TextEdit")
        let r1 = Rect(topLeftX: 100, topLeftY: 120, width: 800, height: 600)
        let r2 = Rect(topLeftX: 1200, topLeftY: 300, width: 700, height: 500)
        let w1 = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: r1)
        let w2 = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: r2)
        let otherWindow = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: other, rect: Rect(topLeftX: 30, topLeftY: 30, width: 300, height: 200))
        defer { for w in [w1, w2, otherWindow] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let hid = await manager.hideMember(w1, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hid)

        // Any hidden member -> shows the hidden ones and leaves the already shown one visible.
        var result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w1))
        XCTAssertFalse(manager.isHidden(w2))
        let r1AfterShow = try await w1.getAxRect(.cancellable)
        let r2AfterShow = try await w2.getAxRect(.cancellable)
        XCTAssertEqual(r1AfterShow, r1)
        XCTAssertEqual(r2AfterShow, r2)

        // Shown members, none focused -> focuses the most recent shown member.
        XCTAssertTrue(otherWindow.focusWindow())
        result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(globalFocus.windowOrNil === w1)

        // A member is focused -> hides all members (parked at the hide corner).
        result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(manager.isHidden(w1))
        XCTAssertTrue(manager.isHidden(w2))
        let parked1 = try await w1.getAxRect(.cancellable)
        let parked2 = try await w2.getAxRect(.cancellable)
        let monitor = FakeMonitor.ultrawide
        let expected1 = manager.parkOrigin(for: w1, monitor: monitor, monitors: [monitor], size: r1.size)
        let expected2 = manager.parkOrigin(for: w2, monitor: monitor, monitors: [monitor], size: r2.size)
        XCTAssertEqual(parked1?.topLeftCorner, expected1)
        XCTAssertEqual(parked2?.topLeftCorner, expected2)
    }

    func testToggleFocusesMostRecentShownMember() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let other = TestApp(bundleId: "com.apple.TextEdit")
        let w1 = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let w2 = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 600, topLeftY: 100, width: 400, height: 300))
        let otherWindow = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: other, rect: Rect(topLeftX: 30, topLeftY: 30, width: 300, height: 200))
        defer { for w in [w1, w2, otherWindow] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.focusShownMemberOnFocusedWorkspace(w1)
        await manager.focusShownMemberOnFocusedWorkspace(w2)
        XCTAssertEqual(manager.memberFocusRecency, [w2.windowId, w1.windowId])
        XCTAssertTrue(otherWindow.focusWindow())

        let result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(globalFocus.windowOrNil === w2)
    }

    func testToggleHideShowReturnsFocusToPreviouslyFocusedMember() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let w1 = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let w2 = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 600, topLeftY: 100, width: 400, height: 300))
        defer { for w in [w1, w2] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.focusShownMemberOnFocusedWorkspace(w1)
        XCTAssertTrue(globalFocus.windowOrNil === w1)

        // Hide all members. Hiding must not reorder focus recency towards the higher-id sibling.
        var result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(manager.isHidden(w1))
        XCTAssertTrue(manager.isHidden(w2))

        // Show all members. Focus must return to the member that was focused before the hide.
        result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w1))
        XCTAssertFalse(manager.isHidden(w2))
        XCTAssertTrue(globalFocus.windowOrNil === w1)
    }

    func testToggleTiledFallbackFocusesTiled() async throws {
        config.scratchpad.appIds = [slackBundleId]
        config.enableNormalizationFlattenContainers = false
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let tiled = TestWindow.new(id: 1, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 600, height: 400))
        defer { if tiled.isBound { tiled.unbindFromParent() } }

        let result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(globalFocus.windowOrNil === tiled)
        XCTAssertTrue(tiled.parent is TilingContainer)
        XCTAssertFalse(ScratchpadManager.shared.isHidden(tiled))
    }

    func testCrossWorkspaceMemberMovesToFocusedWorkspace() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let slack = TestApp(bundleId: slackBundleId)
        let ws2 = Workspace.getOrCreate(byName: "2")
        let ws1 = Workspace.getOrCreate(byName: "1")
        let originalRect = Rect(topLeftX: 500, topLeftY: 400, width: 600, height: 400)
        // layoutWorkspaces() parks a window on a non-visible workspace at the hideInCorner corner, so its
        // AX rect is the parking rect and must not be reused as its position.
        let cornerRect = Rect(topLeftX: 3439, topLeftY: 1439, width: 600, height: 400)
        let slackWindow = TestWindow.new(id: 1, parent: ws2.floatingWindowsContainer, app: slack, rect: cornerRect)
        defer { if slackWindow.isBound { slackWindow.unbindFromParent() } }
        slackWindow.isHiddenInCornerForTests = true
        slackWindow.lastFloatingSize = originalRect.size
        XCTAssertTrue(ws1.focusWorkspace())
        XCTAssertNil(globalFocus.windowOrNil)

        let result = await runScratchpad("scratchpad toggle \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(slackWindow.nodeWorkspace === ws1)
        XCTAssertEqual(globalFocus.workspace.name, "1")
        let frame = try await slackWindow.getAxRect(.cancellable)
        let monitor = FakeMonitor.ultrawide
        let expected = Rect(
            topLeftX: monitor.visibleRect.minX,
            topLeftY: monitor.visibleRect.minY,
            width: 600,
            height: 400,
        )
        XCTAssertEqual(frame, expected) // lastFloatingSize fallback, not the parking rect
        XCTAssertTrue(rectIsInside(expected, monitor.visibleRect))
        // The corner-parked state is cleared, so a later refresh's unhideFromCorner() cannot overwrite the rect.
        XCTAssertFalse(slackWindow.isHiddenInCorner)
        XCTAssertNil(ScratchpadManager.shared.windowPositions[slackWindow.windowId])
    }

    func testShowingOneAppLeavesOtherAppHidden() async throws {
        config.scratchpad.appIds = [slackBundleId, granolaBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let granola = TestApp(bundleId: granolaBundleId)
        let slackWindow = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let granolaWindow = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: granola, rect: Rect(topLeftX: 500, topLeftY: 200, width: 400, height: 300))
        defer { for w in [slackWindow, granolaWindow] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let hidSlack = await manager.hideMember(slackWindow, origin: .cli, event: "scratchpad.moved")
        let hidGranola = await manager.hideMember(granolaWindow, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidSlack && hidGranola)

        let result = await runScratchpad("scratchpad summon \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(manager.isHidden(slackWindow))
        XCTAssertTrue(manager.isHidden(granolaWindow))
    }

    func testStoreFallbackRelativeCarryAndClampDoesNotOverwrite() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let manager = ScratchpadManager.shared
        let store = manager.store
        let slack = TestApp(bundleId: slackBundleId)
        let ultra = FakeMonitor.ultrawide
        let ultraKey = manager.currentSetupKey()
        let savedRect = Rect(topLeftX: 2000, topLeftY: 600, width: 800, height: 600)
        store.remember(savedRect, bundleId: slackBundleId, monitor: ultra, setupKey: ultraKey)

        let laptop = FakeMonitor.standard
        setTestMonitorsOverride([laptop])
        let laptopKey = manager.currentSetupKey()
        XCTAssertNotEqual(ultraKey, laptopKey)
        let ws = globalFocus.workspace
        // A fresh hidden window with no per-window position: only the durable store knows about it.
        let slackWindow = TestWindow.new(id: 1, parent: macosScratchpadWindowsContainer, app: slack, rect: Rect(topLeftX: 10, topLeftY: 10, width: 500, height: 400))
        defer { if slackWindow.isBound { slackWindow.unbindFromParent() } }
        manager.hiddenWindowIds.insert(slackWindow.windowId)

        let result = await runScratchpad("scratchpad show \(slackBundleId)")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(slackWindow.nodeWorkspace === ws)
        let frameRect = try await slackWindow.getAxRect(.cancellable)
        let frame = try XCTUnwrap(frameRect)
        XCTAssertTrue(rectIsInside(frame, laptop.visibleRect))
        XCTAssertEqual(frame.size, savedRect.size)
        XCTAssertNotEqual(frame.topLeftCorner, savedRect.topLeftCorner)

        // Showing must never overwrite the ultrawide entry nor create a laptop entry.
        let after = try XCTUnwrap(store.saved(bundleId: slackBundleId, setupKey: ultraKey, monitorTopLeft: ultra.rect.topLeftCorner))
        XCTAssertEqual(after.rect, savedRect)
        XCTAssertNil(store.saved(bundleId: slackBundleId, setupKey: laptopKey, monitorTopLeft: laptop.rect.topLeftCorner))
    }

    func testPerWindowPositionCarriesOverAcrossMonitorsOfTheSetup() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ultrawide = FakeMonitor(width: 3440, height: 1440, topLeftX: 0, topLeftY: 0, name: "Ultra", monitorAppKitNsScreenScreensId: 1, isMain: true)
        let laptop = FakeMonitor(width: 1920, height: 1080, topLeftX: 3440, topLeftY: 0, name: "Laptop", monitorAppKitNsScreenScreensId: 2)
        setTestMonitorsOverride([ultrawide, laptop])
        let ws = globalFocus.workspace
        XCTAssertTrue(laptop.setVisibleWorkspace(ws))
        XCTAssertTrue(ws.focusWorkspace())
        XCTAssertEqual(ws.workspaceMonitorInfo.rect.topLeftCorner, laptop.rect.topLeftCorner)

        let manager = ScratchpadManager.shared
        let slack = TestApp(bundleId: slackBundleId)
        // Centered on the ultrawide: relative (0.5, 0.25) of the ultrawide rect.
        let ultraRect = Rect(topLeftX: 1720, topLeftY: 360, width: 800, height: 600)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: ultraRect)
        defer { if w.isBound { w.unbindFromParent() } }
        let setupKey = manager.currentSetupKey()
        XCTAssertEqual(setupKey, ScratchpadStore.setupKey(monitors: [ultrawide, laptop]))

        let hid = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hid)
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], ultraRect)

        // Shown on the focused laptop monitor: carried over relative to the ultrawide and clamped.
        let shown = await runScratchpad("scratchpad show \(slackBundleId)")

        XCTAssertEqual(shown.rawValue, 0)
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(frame, Rect(topLeftX: 4400, topLeftY: 270, width: 800, height: 600))
        XCTAssertTrue(rectIsInside(try XCTUnwrap(frame), laptop.visibleRect))
        // Never rewrite the saved entry.
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], ultraRect)
        XCTAssertEqual(
            manager.store.saved(bundleId: slackBundleId, setupKey: setupKey, monitorTopLeft: ultrawide.rect.topLeftCorner)?.rect,
            ultraRect,
        )
        XCTAssertNil(manager.store.saved(bundleId: slackBundleId, setupKey: setupKey, monitorTopLeft: laptop.rect.topLeftCorner))
    }

    func testShowHiddenWindowWithoutSavedPositionIgnoresParkRect() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let manager = ScratchpadManager.shared
        let slack = TestApp(bundleId: slackBundleId)
        let monitor = FakeMonitor.ultrawide
        let parkedRect = Rect(
            topLeftX: monitor.visibleRect.maxX - 400,
            topLeftY: monitor.visibleRect.maxY - 300,
            width: 400,
            height: 300,
        )
        let w = TestWindow.new(id: 1, parent: macosScratchpadWindowsContainer, app: slack, rect: parkedRect)
        defer { if w.isBound { w.unbindFromParent() } }
        w.lastFloatingSize = CGSize(width: 400, height: 300)
        manager.hiddenWindowIds.insert(w.windowId)

        let result = await runScratchpad("scratchpad show \(slackBundleId)")

        XCTAssertEqual(result.rawValue, 0)
        XCTAssertFalse(manager.isHidden(w))
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(
            frame,
            Rect(topLeftX: monitor.visibleRect.minX, topLeftY: monitor.visibleRect.minY, width: 400, height: 300),
        )
        XCTAssertNil(manager.windowPositions[w.windowId])
    }

    func testParkHiddenWindowFallsBackToMonitorVisibleSize() async throws {
        let ws = globalFocus.workspace
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, rect: Rect(topLeftX: 10, topLeftY: 10, width: 100, height: 100))
        defer { if w.isBound { w.unbindFromParent() } }
        w.lastFloatingSize = nil
        let monitor = FakeMonitor.ultrawide
        let manager = ScratchpadManager.shared

        manager.parkHiddenWindow(w, on: monitor, monitors: [monitor], size: nil)

        let rawFrame = try await w.getAxRect(.cancellable)
        let frame = try XCTUnwrap(rawFrame)
        XCTAssertEqual(
            frame.topLeftCorner,
            manager.parkOrigin(for: w, monitor: monitor, monitors: [monitor], size: monitor.visibleRect.size),
        )
        XCTAssertEqual(frame.size, monitor.visibleRect.size)
    }
}
