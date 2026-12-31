@testable import AppBundle
import Common
import XCTest

@MainActor final class ScratchpadNativeActivationTest: XCTestCase {
    private let slackBundleId = "com.tinyspeck.slackmacgap"
    private let textEditBundleId = "com.apple.TextEdit"
    private var savedLastKnown: OpaqueWindowId? = nil
    private var savedAppForTests: (any AbstractApp)? = nil

    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        savedLastKnown = lastKnownNativeFocusedWindowId
        savedAppForTests = appForTests
        lastKnownNativeFocusedWindowId = nil
        appForTests = nil
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-native-activation-\(UUID().uuidString).json")),
        )
    }

    override func tearDown() async throws {
        lastKnownNativeFocusedWindowId = savedLastKnown
        appForTests = savedAppForTests
    }

    func testSummonsAllHiddenWhenNoVisibleWindow() async throws {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let a = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let b = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 600, topLeftY: 100, width: 400, height: 300))
        defer { for w in [a, b] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(a, origin: .cli, event: "scratchpad.moved")
        await manager.hideMember(b, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(manager.isHidden(a) && manager.isHidden(b))

        lastKnownNativeFocusedWindowId = 999
        appForTests = slack
        slack.focusedWindow = a

        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertTrue(handled)
        XCTAssertFalse(manager.isHidden(a))
        XCTAssertFalse(manager.isHidden(b))
        XCTAssertTrue(a.nodeWorkspace === ws)
        XCTAssertTrue(b.nodeWorkspace === ws)
        let focused = try XCTUnwrap(globalFocus.windowOrNil)
        XCTAssertTrue(manager.actableMembers(forApp: slackBundleId).contains { $0.windowId == focused.windowId })
        XCTAssertEqual(slack.focusedWindow?.windowId, focused.windowId)
    }

    func testVisibleWindowPreventsSummonAndCallsNativeFocus() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let tiled = TestWindow.new(id: 1, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 600, height: 400))
        let hidden = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { for w in [tiled, hidden] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(manager.isHidden(hidden))

        lastKnownNativeFocusedWindowId = 999
        appForTests = slack
        slack.focusedWindow = hidden

        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertTrue(handled)
        XCTAssertTrue(manager.isHidden(hidden))
        XCTAssertEqual(globalFocus.windowOrNil?.windowId, tiled.windowId)
        XCTAssertEqual(slack.focusedWindow?.windowId, tiled.windowId)
    }

    func testCloseSuppressionIsTimeBasedAndAnyApp() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let other = TestApp(bundleId: textEditBundleId)
        let otherWindow = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: other, rect: Rect(topLeftX: 20, topLeftY: 20, width: 200, height: 200))
        let a = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let b = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 600, topLeftY: 100, width: 400, height: 300))
        defer { for w in [otherWindow, a, b] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(a, origin: .cli, event: "scratchpad.moved")
        await manager.hideMember(b, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(manager.isHidden(a) && manager.isHidden(b))

        var finderCalled = false
        manager.activateFinderForTests = { finderCalled = true }
        let emptyWorkspace = Workspace.getOrCreate(byName: "empty-native-activation")
        XCTAssertTrue(emptyWorkspace.focusWorkspace())
        XCTAssertNil(globalFocus.windowOrNil)
        XCTAssertFalse(finderCalled)

        let t0 = Date(timeIntervalSince1970: 1_000_000)
        manager.noteWindowClosed(otherWindow, at: t0)
        lastKnownNativeFocusedWindowId = 999
        appForTests = slack
        slack.focusedWindow = a

        let suppressed = await manager.handleNativeActivationAfterRefresh(now: t0.addingTimeInterval(0.1))
        XCTAssertFalse(suppressed)
        XCTAssertTrue(manager.isHidden(a))
        XCTAssertTrue(manager.isHidden(b))
        XCTAssertEqual(lastKnownNativeFocusedWindowId, a.windowId)
        XCTAssertTrue(finderCalled) // focusNonScratchpadWindow ran: empty focused workspace -> Finder fallback
        XCTAssertNil(globalFocus.windowOrNil)
        XCTAssertTrue(globalFocus.workspace === emptyWorkspace)

        // Native focus still lagging on the hidden window (no id change) -> no re-trigger even after
        // the suppression window expires.
        appForTests = slack
        slack.focusedWindow = a
        let unchanged = await manager.handleNativeActivationAfterRefresh(now: t0.addingTimeInterval(1.0))
        XCTAssertFalse(unchanged)
        XCTAssertTrue(manager.isHidden(a))
        XCTAssertTrue(manager.isHidden(b))

        // A later real activation (native focused id changes to the hidden window) summons.
        lastKnownNativeFocusedWindowId = otherWindow.windowId
        appForTests = slack
        slack.focusedWindow = a
        let summoned = await manager.handleNativeActivationAfterRefresh(now: t0.addingTimeInterval(1.0))
        XCTAssertTrue(summoned)
        XCTAssertFalse(manager.isHidden(a))
        XCTAssertFalse(manager.isHidden(b))
    }

    func testNoActWhenNativeFocusIdUnchanged() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let hidden = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { if hidden.isBound { hidden.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")

        lastKnownNativeFocusedWindowId = hidden.windowId
        appForTests = slack
        slack.focusedWindow = hidden

        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertFalse(handled)
        XCTAssertTrue(manager.isHidden(hidden))
    }

    func testNoInterceptionInLightSession() async throws {
        let source = try String(contentsOf: projectRoot.appending(path: "Sources/AppBundle/layout/refresh.swift"), encoding: .utf8)
        let lightStart = try XCTUnwrap(source.range(of: "func runLightSession"))
        let lightEnd = try XCTUnwrap(source.range(of: "enum RunSessionGuard", range: lightStart.upperBound ..< source.endIndex))
        let lightBody = String(source[lightStart.lowerBound ..< lightEnd.lowerBound])
        XCTAssertFalse(lightBody.contains("handleNativeActivationAfterRefresh"))

        let heavyStart = try XCTUnwrap(source.range(of: "func runHeavyCompleteRefreshSession"))
        let heavyBody = String(source[heavyStart.lowerBound ..< lightStart.lowerBound])
        let gcMonitorsRange = try XCTUnwrap(heavyBody.range(of: "await gcMonitors()"))
        let handleRange = try XCTUnwrap(heavyBody.range(of: "handleNativeActivationAfterRefresh"))
        XCTAssertLessThan(gcMonitorsRange.lowerBound, handleRange.lowerBound)

        // Hide with nothing else focusable uses the Finder fallback and leaves lastKnown untouched.
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let hidden = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { if hidden.isBound { hidden.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        var finderCalled = false
        manager.activateFinderForTests = { finderCalled = true }
        lastKnownNativeFocusedWindowId = 999
        let before = lastKnownNativeFocusedWindowId
        XCTAssertTrue(hidden.focusWindow())

        let hid = await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")

        XCTAssertTrue(hid)
        XCTAssertTrue(finderCalled)
        XCTAssertEqual(lastKnownNativeFocusedWindowId, before)

        // Later native focus on the hidden window is an id change -> summons.
        appForTests = slack
        slack.focusedWindow = hidden
        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertTrue(handled)
        XCTAssertFalse(manager.isHidden(hidden))
        XCTAssertEqual(globalFocus.windowOrNil?.windowId, hidden.windowId)
    }

    func testUpdateFocusCacheSkipsHiddenWindow() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let hidden = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { if hidden.isBound { hidden.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")

        lastKnownNativeFocusedWindowId = 999
        updateFocusCache(hidden)

        XCTAssertEqual(lastKnownNativeFocusedWindowId, 999)
        XCTAssertNotEqual(globalFocus.windowOrNil?.windowId, hidden.windowId)
    }

    func testNativeActivationSkipsHiddenAppWindowsAndSummons() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let hiddenMember = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        let hiddenAppWindow = TestWindow.new(id: 2, parent: ws.macOsNativeHiddenAppsWindowsContainer, app: slack, rect: Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200))
        defer { for w in [hiddenMember, hiddenAppWindow] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(hiddenMember, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(manager.isHidden(hiddenMember))

        lastKnownNativeFocusedWindowId = 999
        appForTests = slack
        slack.focusedWindow = hiddenMember

        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertTrue(handled)
        XCTAssertFalse(manager.isHidden(hiddenMember))
        XCTAssertEqual(globalFocus.windowOrNil?.windowId, hiddenMember.windowId)
    }

    func testNativeActivationVisibleRedirectPicksLowestWindowId() async {
        config.scratchpad.appIds = [slackBundleId]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: slackBundleId)
        let tiledHigh = TestWindow.new(id: 5, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))
        let tiledLow = TestWindow.new(id: 3, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 300, topLeftY: 0, width: 300, height: 200))
        let hidden = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300))
        defer { for w in [tiledHigh, tiledLow, hidden] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(manager.isHidden(hidden))

        lastKnownNativeFocusedWindowId = 999
        appForTests = slack
        slack.focusedWindow = hidden

        let handled = await manager.handleNativeActivationAfterRefresh()

        XCTAssertTrue(handled)
        XCTAssertTrue(manager.isHidden(hidden))
        XCTAssertEqual(globalFocus.windowOrNil?.windowId, tiledLow.windowId)
    }
}
