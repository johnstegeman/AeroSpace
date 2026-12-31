@testable import AppBundle
import Common
import XCTest

@MainActor final class ScratchpadMoveCaptureTest: XCTestCase {
    private let slackBundleId = "com.tinyspeck.slackmacgap"

    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        config.scratchpad.appIds = [slackBundleId]
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-move-capture-\(UUID().uuidString).json")),
        )
    }


    func testUserDragIsCaptured() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let rectA = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: rectA)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let setupKey = manager.currentSetupKey()
        manager.lastSetupKey = setupKey

        // First capture only baselines.
        await manager.captureUserMoves_nonCancellable()
        XCTAssertNil(manager.windowPositions[w.windowId]?[setupKey])

        let rectB = Rect(topLeftX: 500, topLeftY: 250, width: 420, height: 310)
        w.setRectForTest(rectB) // user drag
        await manager.captureUserMoves_nonCancellable()

        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rectB)
        let saved = manager.store.saved(
            bundleId: slackBundleId,
            setupKey: setupKey,
            monitorTopLeft: FakeMonitor.ultrawide.rect.topLeftCorner,
        )
        XCTAssertEqual(saved?.rect, rectB)
    }

    func testSetAxFrameInvalidatesWithoutRecording() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let rectA = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: rectA)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let setupKey = manager.currentSetupKey()
        manager.lastSetupKey = setupKey
        await manager.captureUserMoves_nonCancellable() // baseline

        // AeroSpace-owned frame write: invalidates the baseline, must not be recorded.
        w.setAxFrame(Point(x: 700, y: 300), CGSize(width: 410, height: 310))
        await manager.captureUserMoves_nonCancellable()
        XCTAssertNil(manager.windowPositions[w.windowId]?[setupKey])
        XCTAssertNil(manager.store.saved(bundleId: slackBundleId, setupKey: setupKey, monitorTopLeft: FakeMonitor.ultrawide.rect.topLeftCorner))

        // The re-baseline happened at the AeroSpace-written frame: a subsequent user move records.
        let rectB = Rect(topLeftX: 900, topLeftY: 400, width: 410, height: 310)
        w.setRectForTest(rectB)
        await manager.captureUserMoves_nonCancellable()
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rectB)
    }

    func testShowClampParkAreNotRecordedAsMoves() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let ultra = FakeMonitor.ultrawide
        let userRect = Rect(topLeftX: 2000, topLeftY: 600, width: 800, height: 600)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: userRect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let store = manager.store
        let ultraKey = manager.currentSetupKey()
        manager.lastSetupKey = ultraKey
        await manager.captureUserMoves_nonCancellable() // baseline at userRect
        manager.recordUserMove(of: w, rect: userRect)

        // Hide parks the window through setAxFrame.
        let hiddenOk = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hiddenOk)
        XCTAssertEqual(manager.windowPositions[w.windowId]?[ultraKey], userRect)

        // Switch to the laptop setup, show, and capture: show's clamp/unpark must not overwrite anything.
        let laptop = FakeMonitor.standard
        setTestMonitorsOverride([laptop])
        let laptopKey = manager.currentSetupKey()
        XCTAssertNotEqual(ultraKey, laptopKey)
        manager.lastSetupKey = laptopKey
        await gcMonitors()
        await manager.showMember(w, origin: .cli)
        XCTAssertFalse(manager.isHidden(w))
        await manager.captureUserMoves_nonCancellable()

        XCTAssertEqual(manager.windowPositions[w.windowId]?[ultraKey], userRect)
        XCTAssertNil(manager.windowPositions[w.windowId]?[laptopKey])
        let ultraSaved = store.saved(bundleId: slackBundleId, setupKey: ultraKey, monitorTopLeft: ultra.rect.topLeftCorner)
        XCTAssertEqual(ultraSaved?.rect, userRect)
        XCTAssertNil(store.saved(bundleId: slackBundleId, setupKey: laptopKey, monitorTopLeft: laptop.rect.topLeftCorner))
    }

    func testInvisibleWorkspaceAndHiddenInCornerSkipped() async throws {
        let ws = globalFocus.workspace
        let invisibleWs = Workspace.getOrCreate(byName: "invisible-capture")
        let slack = TestApp(bundleId: slackBundleId)
        let rectA = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let invisible = TestWindow.new(id: 1, parent: invisibleWs.floatingWindowsContainer, app: slack, rect: rectA)
        let corner = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: rectA)
        defer {
            if invisible.isBound { invisible.unbindFromParent() }
            if corner.isBound { corner.unbindFromParent() }
        }
        let manager = ScratchpadManager.shared
        let setupKey = manager.currentSetupKey()
        manager.lastSetupKey = setupKey
        await manager.captureUserMoves_nonCancellable() // baselines only for the visible, non-corner member

        invisible.setRectForTest(Rect(topLeftX: 500, topLeftY: 250, width: 420, height: 310))
        corner.setRectForTest(Rect(topLeftX: 600, topLeftY: 350, width: 420, height: 310))
        corner.isHiddenInCornerForTests = true
        await manager.captureUserMoves_nonCancellable()

        XCTAssertNil(manager.windowPositions[invisible.windowId]?[setupKey])
        XCTAssertNil(manager.windowPositions[corner.windowId]?[setupKey])

        // Coming back from hidden-in-corner re-baselines instead of recording whatever the AX rect is.
        corner.isHiddenInCornerForTests = false
        await manager.captureUserMoves_nonCancellable()
        XCTAssertNil(manager.windowPositions[corner.windowId]?[setupKey])

        let rectC = Rect(topLeftX: 150, topLeftY: 150, width: 420, height: 310)
        corner.setRectForTest(rectC)
        await manager.captureUserMoves_nonCancellable()
        XCTAssertEqual(manager.windowPositions[corner.windowId]?[setupKey], rectC)
    }

    func testCaptureSkippedUntilSetupHandled() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.lastSetupKey = manager.currentSetupKey()
        await manager.captureUserMoves_nonCancellable() // baseline

        let laptop = FakeMonitor.standard
        setTestMonitorsOverride([laptop])
        let laptopKey = ScratchpadStore.setupKey(monitors: [laptop])
        w.setRectForTest(Rect(topLeftX: 500, topLeftY: 250, width: 420, height: 310))
        await manager.captureUserMoves_nonCancellable()
        XCTAssertNil(manager.windowPositions[w.windowId]?[laptopKey])
        XCTAssertNotEqual(manager.lastSetupKey, manager.currentSetupKey())

        await gcMonitors()
        await manager.handleSetupChangeIfNeeded(monitors: [laptop])
        XCTAssertEqual(manager.lastSetupKey, laptopKey)

        // After setup handling, capture works again (needs a fresh baseline after setup's setAxFrame writes).
        await manager.captureUserMoves_nonCancellable()
        let rectC = Rect(topLeftX: 60, topLeftY: 70, width: 420, height: 310)
        w.setRectForTest(rectC)
        await manager.captureUserMoves_nonCancellable()
        XCTAssertEqual(manager.windowPositions[w.windowId]?[laptopKey], rectC)
    }

    func testFirstSetupRunOnlyRecordsKeyAndParksHidden() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let visibleRect = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let visible = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: visibleRect)
        let hiddenRect = Rect(topLeftX: 300, topLeftY: 150, width: 400, height: 300)
        let hidden = TestWindow.new(id: 2, parent: macosScratchpadWindowsContainer, app: slack, rect: hiddenRect)
        defer {
            if visible.isBound { visible.unbindFromParent() }
            if hidden.isBound { hidden.unbindFromParent() }
        }
        let manager = ScratchpadManager.shared
        manager.hiddenWindowIds.insert(hidden.windowId)
        XCTAssertNil(manager.lastSetupKey)

        let laptop = FakeMonitor.standard
        setTestMonitorsOverride([laptop])
        await gcMonitors()
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        await manager.handleSetupChangeIfNeeded(monitors: [laptop])

        XCTAssertEqual(manager.lastSetupKey, ScratchpadStore.setupKey(monitors: [laptop]))
        // Visible member is left exactly where it was (not repositioned on the first run).
        let visibleFrame = try await visible.getAxRect(.cancellable)
        XCTAssertEqual(visibleFrame, visibleRect)
        // Hidden member is parked at the hideInCorner corner without any position/store writes.
        let expectedOrigin = manager.parkOrigin(for: hidden, monitor: focusedMonitor, monitors: [laptop], size: hiddenRect.size)
        let hiddenFrame = try await hidden.getAxRect(.cancellable)
        XCTAssertEqual(
            hiddenFrame,
            Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: hiddenRect.width, height: hiddenRect.height),
        )
        XCTAssertTrue(manager.isHidden(hidden))
        XCTAssertTrue(manager.windowPositions.isEmpty)
        XCTAssertNil(manager.store.saved(bundleId: slackBundleId, setupKey: manager.lastSetupKey!, monitorTopLeft: focusedMonitor.rect.topLeftCorner))
    }

    func testSetupChangeSkippedWhileModelMonitorsStale() async throws {
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let ultraRect = Rect(topLeftX: 2000, topLeftY: 600, width: 800, height: 600)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: ultraRect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let ultraKey = manager.currentSetupKey()
        manager.lastSetupKey = ultraKey

        // A light session can see fresh monitors before Monitor nodes are reconciled: a mismatched
        // monitors argument must be ignored without consuming the setup change.
        await manager.handleSetupChangeIfNeeded(monitors: [FakeMonitor.standard])

        XCTAssertEqual(manager.lastSetupKey, ultraKey)
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(frame, ultraRect)

        // The post-gcMonitors heavy session owns the real change.
        let laptop = FakeMonitor.standard
        setTestMonitorsOverride([laptop])
        await gcMonitors()
        await manager.handleSetupChangeIfNeeded(monitors: [laptop])
        XCTAssertEqual(manager.lastSetupKey, ScratchpadStore.setupKey(monitors: [laptop]))
    }

    func testSetupChangeClampsAndCornerParks() async throws {
        let ws = globalFocus.workspace
        let invisibleWs = Workspace.getOrCreate(byName: "invisible-setup")
        let slack = TestApp(bundleId: slackBundleId)
        let ultra = FakeMonitor.ultrawide
        let laptop = FakeMonitor.standard
        let ultraKey = ScratchpadStore.setupKey(monitors: [ultra])
        let laptopKey = ScratchpadStore.setupKey(monitors: [laptop])
        XCTAssertNotEqual(ultraKey, laptopKey)

        let ultraRect = Rect(topLeftX: 2000, topLeftY: 600, width: 800, height: 600)
        let visible = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: ultraRect)
        let invisibleRect = Rect(topLeftX: 2500, topLeftY: 800, width: 800, height: 600)
        let invisible = TestWindow.new(id: 2, parent: invisibleWs.floatingWindowsContainer, app: slack, rect: invisibleRect)
        let cornerRect = Rect(topLeftX: 200, topLeftY: 200, width: 500, height: 400)
        let corner = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: slack, rect: cornerRect)
        corner.isHiddenInCornerForTests = true
        let hiddenRect = Rect(topLeftX: 300, topLeftY: 150, width: 400, height: 300)
        let hidden = TestWindow.new(id: 4, parent: macosScratchpadWindowsContainer, app: slack, rect: hiddenRect)
        defer {
            for w in [visible, invisible, corner, hidden] where w.isBound { w.unbindFromParent() }
        }
        let manager = ScratchpadManager.shared
        let store = manager.store
        manager.hiddenWindowIds.insert(hidden.windowId)
        manager.lastSetupKey = ultraKey
        manager.recordUserMove(of: visible, rect: ultraRect)
        manager.windowPositions[hidden.windowId] = [ultraKey: hiddenRect]
        let laptopSavedRect = Rect(topLeftX: 50, topLeftY: 60, width: 700, height: 500)
        manager.windowPositions[visible.windowId, default: [:]][laptopKey] = laptopSavedRect

        setTestMonitorsOverride([laptop])
        await gcMonitors()
        await manager.handleSetupChangeIfNeeded(monitors: [laptop])

        XCTAssertEqual(manager.lastSetupKey, laptopKey)
        // Visible member is repositioned for the new setup (clamped inside the laptop).
        let visibleFrame = try await visible.getAxRect(.cancellable)
        XCTAssertEqual(visibleFrame, laptopSavedRect)
        // Members on invisible workspaces and hidden-in-corner members are untouched.
        let invisibleFrame = try await invisible.getAxRect(.cancellable)
        XCTAssertEqual(invisibleFrame, invisibleRect)
        let cornerFrame = try await corner.getAxRect(.cancellable)
        XCTAssertEqual(cornerFrame, cornerRect)
        // Hidden member re-parks at the corner, stays hidden, and keeps its saved positions.
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        let expectedOrigin = manager.parkOrigin(for: hidden, monitor: focusedMonitor, monitors: [laptop], size: hiddenRect.size)
        let hiddenFrame = try await hidden.getAxRect(.cancellable)
        XCTAssertEqual(
            hiddenFrame,
            Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: hiddenRect.width, height: hiddenRect.height),
        )
        XCTAssertTrue(manager.isHidden(hidden))
        XCTAssertEqual(manager.windowPositions[visible.windowId]?[ultraKey], ultraRect)
        XCTAssertEqual(manager.windowPositions[hidden.windowId]?[ultraKey], hiddenRect)
        XCTAssertNil(manager.windowPositions[hidden.windowId]?[laptopKey])
        XCTAssertNil(manager.windowPositions[invisible.windowId]?[laptopKey])
        XCTAssertNil(manager.windowPositions[corner.windowId]?[laptopKey])
        let ultraSaved = store.saved(bundleId: slackBundleId, setupKey: ultraKey, monitorTopLeft: ultra.rect.topLeftCorner)
        XCTAssertEqual(ultraSaved?.rect, ultraRect)
    }

    func testNilBundleIdSkipsStoreButRecordsWindowPosition() async throws {
        let ws = globalFocus.workspace
        let appWithoutBundleId = TestApp(bundleId: nil)
        let rect = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: appWithoutBundleId, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        let setupKey = manager.currentSetupKey()

        manager.recordUserMove(of: w, rect: rect)
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rect)
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.store.storageURL.path))

        let hid = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hid)
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rect)
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.store.storageURL.path))
    }
}
