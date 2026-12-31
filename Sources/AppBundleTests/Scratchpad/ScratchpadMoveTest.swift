@testable import AppBundle
import Common
import XCTest

@MainActor final class ScratchpadMoveTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-move-\(UUID().uuidString).json"))
        )
    }

    private func runScratchpad(_ raw: String) async -> BinaryExitCode {
        let command = parseSingleCommand(raw) as! ScratchpadCommand
        return await command.run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
    }

    func testMoveFocusedFloatingHidesAndMovesFocus() async throws {
        let ws = globalFocus.workspace
        let app = TestApp(bundleId: "com.apple.TextEdit")
        let w1 = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: app, rect: Rect(topLeftX: 100, topLeftY: 80, width: 400, height: 300))
        let w2 = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: app, rect: Rect(topLeftX: 50, topLeftY: 40, width: 400, height: 300))
        defer { for w in [w1, w2] where w.isBound { w.unbindFromParent() } }
        XCTAssertTrue(w1.focusWindow())
        let before = lastKnownNativeFocusedWindowId
        let result = await runScratchpad("scratchpad move")
        XCTAssertEqual(result.rawValue, 0)
        XCTAssertTrue(ScratchpadManager.shared.isHidden(w1))
        XCTAssertTrue(ScratchpadManager.shared.explicitMemberIds.contains(w1.windowId))
        XCTAssertEqual(globalFocus.windowOrNil, w2)
        XCTAssertEqual(lastKnownNativeFocusedWindowId, before) // hide must not write it
        let key = ScratchpadManager.shared.currentSetupKey()
        XCTAssertEqual(ScratchpadManager.shared.windowPositions[w1.windowId]?[key]?.topLeftCorner, Point(x: 100, y: 80))
        let rect = try await w1.getAxRect(.cancellable)
        let parked = try XCTUnwrap(rect)
        let expectedCorner = Point(
            x: FakeMonitor.ultrawide.visibleRect.bottomRightCorner.x - 1,
            y: FakeMonitor.ultrawide.visibleRect.bottomRightCorner.y - 1
        )
        XCTAssertEqual(parked.topLeftCorner, expectedCorner)
        XCTAssertEqual(parked.size, CGSize(width: 400, height: 300))
    }

    func testMoveRefusesTiledWindow() async throws {
        let ws = globalFocus.workspace
        let w = TestWindow.new(id: 1, parent: ws.rootTilingContainer, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))
        defer { if w.isBound { w.unbindFromParent() } }
        XCTAssertTrue(w.focusWindow())
        let result = await runScratchpad("scratchpad move")
        XCTAssertNotEqual(result.rawValue, 0)
        XCTAssertFalse(ScratchpadManager.shared.isHidden(w))
        XCTAssertTrue(w.parent is TilingContainer)
    }

    func testMoveBundleIdHidesAllShownMembers() async throws {
        config.scratchpad.appIds = ["com.tinyspeck.slackmacgap"]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: "com.tinyspeck.slackmacgap")
        let a = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 1, topLeftY: 1, width: 100, height: 100))
        let b = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 2, topLeftY: 2, width: 100, height: 100))
        defer { for w in [a, b] where w.isBound { w.unbindFromParent() } }
        let r = await runScratchpad("scratchpad move com.tinyspeck.slackmacgap")
        XCTAssertEqual(r.rawValue, 0)
        XCTAssertTrue(ScratchpadManager.shared.isHidden(a) && ScratchpadManager.shared.isHidden(b))
    }

    func testHideWithNothingElseFocusableUsesFinderFallback() async throws {
        let ws = globalFocus.workspace
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: TestApp(bundleId: "com.apple.TextEdit"), rect: Rect(topLeftX: 10, topLeftY: 10, width: 200, height: 200))
        defer { if w.isBound { w.unbindFromParent() } }
        XCTAssertTrue(w.focusWindow())
        let before = lastKnownNativeFocusedWindowId
        var finderCalled = false
        ScratchpadManager.shared.activateFinderForTests = { finderCalled = true }
        _ = await runScratchpad("scratchpad move")
        XCTAssertTrue(finderCalled)
        XCTAssertEqual(lastKnownNativeFocusedWindowId, before)
    }

    func testTelemetryPayloadKeys() {
        let p = scratchpadTelemetryPayload(appBundleId: "com.tinyspeck.slackmacgap", windowId: 7, origin: .hotkey)
        XCTAssertEqual(p["appBundleId"], .string("com.tinyspeck.slackmacgap"))
        XCTAssertEqual(p["origin"], .string("hotkey"))
        XCTAssertEqual(p["windowId"], .int(7))
        let noBundleId = scratchpadTelemetryPayload(appBundleId: nil, windowId: 8, origin: .cli)
        XCTAssertEqual(noBundleId["appBundleId"], .string("")) // key is always present
        XCTAssertEqual(noBundleId["origin"], .string("cli"))
        XCTAssertEqual(noBundleId["windowId"], .int(8))
    }

    func testOptimalHideCornerPicksTheSideAwayFromAnotherMonitor() {
        let left = FakeMonitor(width: 1920, height: 1080, topLeftX: 0, topLeftY: 0, name: "Left", monitorAppKitNsScreenScreensId: 1)
        let right = FakeMonitor(width: 1920, height: 1080, topLeftX: 1920, topLeftY: 0, name: "Right", monitorAppKitNsScreenScreensId: 2)
        let monitors: [MonitorInfo] = [left, right]
        let manager = ScratchpadManager.shared
        XCTAssertEqual(manager.optimalHideCorner(for: left, monitors: monitors), .bottomLeftCorner)
        XCTAssertEqual(manager.optimalHideCorner(for: right, monitors: monitors), .bottomRightCorner)
    }

    func testParkOriginUsesCornerMathAndZoomException() {
        let ws = globalFocus.workspace
        let normal = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: TestApp(bundleId: "com.apple.TextEdit"))
        let zoom = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: TestApp(bundleId: "us.zoom.xos"))
        defer { for w in [normal, zoom] where w.isBound { w.unbindFromParent() } }
        let monitor = FakeMonitor(width: 1920, height: 1080, topLeftX: 1920, topLeftY: 0, name: "Right")
        let monitors: [MonitorInfo] = [FakeMonitor(width: 1920, height: 1080), monitor]
        let size = CGSize(width: 300, height: 200)
        let manager = ScratchpadManager.shared
        XCTAssertEqual(
            manager.parkOrigin(for: normal, monitor: monitor, monitors: monitors, size: size),
            monitor.visibleRect.bottomRightCorner - Point(x: 1, y: 1)
        )
        XCTAssertEqual(
            manager.parkOrigin(for: zoom, monitor: monitor, monitors: monitors, size: size),
            monitor.visibleRect.bottomRightCorner
        )
    }

    func testUnparkWindowClampsIntoMonitor() async throws {
        let ws = globalFocus.workspace
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, rect: Rect(topLeftX: 3400, topLeftY: 1400, width: 400, height: 300))
        defer { if w.isBound { w.unbindFromParent() } }
        let monitor = FakeMonitor.ultrawide
        let applied = ScratchpadManager.shared.unparkWindow(w, to: Rect(topLeftX: 3400, topLeftY: 1400, width: 400, height: 300), on: monitor)
        XCTAssertEqual(applied.topLeftCorner, Point(x: monitor.visibleRect.maxX - 400, y: monitor.visibleRect.maxY - 300))
        XCTAssertEqual(applied.size, CGSize(width: 400, height: 300))
        let rect = try await w.getAxRect(.cancellable)
        XCTAssertEqual(rect, applied)
    }
}
