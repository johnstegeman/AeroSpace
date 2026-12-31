@testable import AppBundle
import Common
import Foundation
import XCTest

@MainActor final class ScratchpadPersistenceTest: XCTestCase {
    private let textEditBundleId = "com.apple.TextEdit"

    override func setUp() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        config.scratchpad.appIds = []
        ScratchpadManager.shared = ScratchpadManager(
            store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-persistence-\(UUID().uuidString).json"))
        )
    }

    override func tearDown() async throws {
        ScratchpadManager.shared.resetForTests()
    }

    private func hiddenMemberRect() -> Rect {
        Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
    }

    func testTwoTextEditWindowsAcrossRestart() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let rectA = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let rectB = Rect(topLeftX: 900, topLeftY: 300, width: 500, height: 350)
        let wA = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: rectA)
        let wB = TestWindow.new(id: 22, parent: ws.floatingWindowsContainer, app: textEdit, rect: rectB)
        defer { for w in [wA, wB] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.formUnion([wA.windowId, wB.windowId])
        let hiddenA = await manager.hideMember(wA, origin: .cli, event: "scratchpad.moved")
        let hiddenB = await manager.hideMember(wB, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hiddenA)
        XCTAssertTrue(hiddenB)
        let setupKey = manager.currentSetupKey()
        let idA = try XCTUnwrap(PersistedWindowId(wA))
        let idB = try XCTUnwrap(PersistedWindowId(wB))

        let world = PersistedWorld(isDie: false)

        // World v2 encodes both hidden members with their own positions.
        XCTAssertEqual(world.version, 2)
        let encoded = try JSONEncoder().encode(world)
        let decoded = try JSONDecoder().decode(PersistedWorld.self, from: encoded)
        XCTAssertEqual(decoded.scratchpad.hiddenWindows.map(\.id), [idA, idB])
        XCTAssertEqual(decoded.scratchpad.hiddenWindows.first?.positions[setupKey]?.rect, rectA)
        XCTAssertEqual(decoded.scratchpad.hiddenWindows.last?.positions[setupKey]?.rect, rectB)
        // Hidden members are only in hiddenWindows: memberWindows must not duplicate them.
        XCTAssertTrue(decoded.scratchpad.memberWindows.isEmpty)
        XCTAssertEqual(Set(decoded.scratchpad.explicitMemberIds), [idA, idB])

        // Simulate a restart: forget in-memory state and rebind the windows as ordinary floating windows.
        manager.resetForTests()
        wA.bindAsFloatingWindow(to: ws)
        wB.bindAsFloatingWindow(to: ws)

        try await world.restore()

        let monitor = globalFocus.workspace.workspaceMonitorInfo
        let monitors = globalSortedMonitorInfos
        for (window, rect) in [(wA, rectA), (wB, rectB)] {
            XCTAssertTrue(manager.isHidden(window))
            XCTAssertTrue(window.parent === macosScratchpadWindowsContainer)
            let expectedOrigin = manager.parkOrigin(for: window, monitor: monitor, monitors: monitors, size: rect.size)
            let frame = try await window.getAxRect(.cancellable)
            XCTAssertEqual(
                frame,
                Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: rect.width, height: rect.height),
            )
            XCTAssertEqual(manager.windowPositions[window.windowId]?[setupKey], rect)
        }
    }

    func testPersistedMemberWindowsExcludeHiddenMembersAndRestoreBoth() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let visibleRect = Rect(topLeftX: 500, topLeftY: 200, width: 400, height: 300)
        let hiddenRect = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)
        let visible = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: visibleRect)
        let hidden = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, app: textEdit, rect: hiddenRect)
        defer { for w in [visible, hidden] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.formUnion([visible.windowId, hidden.windowId])
        manager.recordUserMove(of: visible, rect: visibleRect)
        let hid = await manager.hideMember(hidden, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hid)
        let setupKey = manager.currentSetupKey()
        let visibleId = try XCTUnwrap(PersistedWindowId(visible))
        let hiddenId = try XCTUnwrap(PersistedWindowId(hidden))

        let world = PersistedWorld(isDie: false)
        XCTAssertEqual(world.scratchpad.hiddenWindows.map(\.id), [hiddenId])
        XCTAssertEqual(world.scratchpad.memberWindows.map(\.id), [visibleId])

        // Simulate a restart: forget in-memory state and rebind the hidden window as floating.
        manager.resetForTests()
        hidden.bindAsFloatingWindow(to: ws)
        try await world.restore()

        XCTAssertEqual(manager.windowPositions[visible.windowId]?[setupKey], visibleRect)
        XCTAssertEqual(manager.windowPositions[hidden.windowId]?[setupKey], hiddenRect)
        XCTAssertFalse(manager.isHidden(visible))
        XCTAssertTrue(manager.isHidden(hidden))
    }

    func testPersistEverySetupPositions() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let rectUltra = hiddenMemberRect()
        let rectLaptop = Rect(topLeftX: 50, topLeftY: 60, width: 700, height: 500)
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: rectUltra)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.insert(w.windowId)
        let ultraKey = manager.currentSetupKey()
        let laptopKey = ScratchpadStore.setupKey(monitors: [FakeMonitor.standard])
        XCTAssertNotEqual(ultraKey, laptopKey)
        let hidden = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidden)
        manager.windowPositions[w.windowId, default: [:]][laptopKey] = rectLaptop

        let world = PersistedWorld(isDie: false)
        let entry = try XCTUnwrap(world.scratchpad.hiddenWindows.first)
        XCTAssertEqual(entry.positions[ultraKey]?.rect, rectUltra)
        XCTAssertEqual(entry.positions[laptopKey]?.rect, rectLaptop)

        manager.resetForTests()
        try await world.restore()

        XCTAssertEqual(manager.windowPositions[w.windowId]?[ultraKey], rectUltra)
        XCTAssertEqual(manager.windowPositions[w.windowId]?[laptopKey], rectLaptop)
        // The window is parked with the current setup's saved size, not the other setup's.
        let monitor = globalFocus.workspace.workspaceMonitorInfo
        let expectedOrigin = manager.parkOrigin(for: w, monitor: monitor, monitors: globalSortedMonitorInfos, size: rectUltra.size)
        let frame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(
            frame,
            Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: rectUltra.width, height: rectUltra.height),
        )
    }

    func testQuitOrderKeepsHiddenState() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let savedRect = hiddenMemberRect()
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: savedRect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.insert(w.windowId)
        let hidden = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidden)
        let setupKey = manager.currentSetupKey()
        let id = try XCTUnwrap(PersistedWindowId(w))

        // Termination restores every window on screen before saving the world.
        w.setAxFrame(Point(x: 700, y: 400), CGSize(width: 420, height: 310))

        let world = PersistedWorld(isDie: false)

        XCTAssertEqual(world.scratchpad.hiddenWindows.count, 1)
        let entry = try XCTUnwrap(world.scratchpad.hiddenWindows.first { $0.id == id })
        XCTAssertEqual(entry.positions[setupKey]?.rect, savedRect)
        XCTAssertTrue(manager.hiddenWindowIds.contains(w.windowId))
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], savedRect)
    }

    func testDisableEnableUnhidesAndReparksOffscreen() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let rect = hiddenMemberRect()
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.insert(w.windowId)
        let hidden = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidden)
        let setupKey = manager.currentSetupKey()
        let storeEntry = manager.store.saved(
            bundleId: textEditBundleId,
            setupKey: setupKey,
            monitorTopLeft: FakeMonitor.ultrawide.rect.topLeftCorner,
        )
        XCTAssertNotNil(storeEntry)

        manager.unhideAllForDisplay()

        // Disabled: floating on screen in the focused workspace, hidden state kept for re-enable.
        XCTAssertTrue(w.parent === ws.floatingWindowsContainer)
        let shownFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(shownFrame, rect)
        XCTAssertTrue(manager.hiddenWindowIds.contains(w.windowId))
        XCTAssertTrue(manager.isHidden(w))
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rect)
        XCTAssertEqual(
            manager.store.saved(
                bundleId: textEditBundleId,
                setupKey: setupKey,
                monitorTopLeft: FakeMonitor.ultrawide.rect.topLeftCorner,
            ),
            storeEntry,
        )

        manager.reparkHiddenAfterEnable()

        // Enabled again: bound to the hidden container and parked at the hideInCorner corner.
        XCTAssertTrue(w.parent === macosScratchpadWindowsContainer)
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        let expectedOrigin = manager.parkOrigin(for: w, monitor: focusedMonitor, monitors: globalSortedMonitorInfos, size: rect.size)
        let parkedFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(
            parkedFrame,
            Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: rect.width, height: rect.height),
        )
        XCTAssertTrue(manager.hiddenWindowIds.contains(w.windowId))
        XCTAssertEqual(manager.windowPositions[w.windowId]?[setupKey], rect)
    }

    func testEnableCommandUnhidesAndReparks() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let rect = hiddenMemberRect()
        let w = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: textEdit, rect: rect)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.insert(w.windowId)
        let hidden = await manager.hideMember(w, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidden)
        TrayMenuModel.shared.isEnabled = true
        defer { TrayMenuModel.shared.isEnabled = true }

        let off = await EnableCommand(args: EnableCmdArgs(rawArgs: [], targetState: .off)).run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
        XCTAssertEqual(off.rawValue, 0)
        XCTAssertTrue(w.parent === ws.floatingWindowsContainer)
        let shownFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(shownFrame, rect)
        XCTAssertTrue(manager.hiddenWindowIds.contains(w.windowId))

        let on = await EnableCommand(args: EnableCmdArgs(rawArgs: [], targetState: .on)).run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
        XCTAssertEqual(on.rawValue, 0)
        XCTAssertTrue(w.parent === macosScratchpadWindowsContainer)
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        let expectedOrigin = manager.parkOrigin(for: w, monitor: focusedMonitor, monitors: globalSortedMonitorInfos, size: rect.size)
        let parkedFrame = try await w.getAxRect(.cancellable)
        XCTAssertEqual(
            parkedFrame,
            Rect(topLeftX: expectedOrigin.x, topLeftY: expectedOrigin.y, width: rect.width, height: rect.height),
        )
    }

    func testWorkspaceSnapshotExcludesScratchpadWindows() async throws {
        let ws = globalFocus.workspace
        let textEdit = TestApp(bundleId: textEditBundleId)
        let visible = TestWindow.new(
            id: 1,
            parent: ws.floatingWindowsContainer,
            app: textEdit,
            rect: Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300),
        )
        let hiddenWindow = TestWindow.new(
            id: 22,
            parent: ws.floatingWindowsContainer,
            app: textEdit,
            rect: Rect(topLeftX: 900, topLeftY: 300, width: 500, height: 350),
        )
        defer { for w in [visible, hiddenWindow] where w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.explicitMemberIds.insert(hiddenWindow.windowId)
        let hidden = await manager.hideMember(hiddenWindow, origin: .cli, event: "scratchpad.moved")
        XCTAssertTrue(hidden)
        XCTAssertTrue(manager.isHidden(hiddenWindow))

        let snapshotName = "scratchpad-exclusion-\(UUID().uuidString)"
        let url = WorkspaceSnapshot.snapshotURL(name: snapshotName)
        defer { try? FileManager.default.removeItem(at: url) }
        let args = (parseSingleCommand("workspace-snapshot save \(snapshotName)") as! WorkspaceSnapshotCommand).args
        let result = await WorkspaceSnapshotCommand(args: args).run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
        XCTAssertEqual(result.rawValue, 0)

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("TestWindow(1)"))
        XCTAssertFalse(text.contains("TestWindow(22)"))
    }

    func testClosedWindowIdsArePruned() {
        let w = TestWindow.new(id: 1, parent: globalFocus.workspace.floatingWindowsContainer)
        defer { if w.isBound { w.unbindFromParent() } }
        let manager = ScratchpadManager.shared
        manager.hiddenWindowIds.insert(w.windowId)
        manager.explicitMemberIds.insert(w.windowId)
        manager.excludedWindowIds.insert(w.windowId)
        manager.windowPositions[w.windowId] = ["setup": Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10)]
        manager.memberFocusRecency = [w.windowId]
        manager.lastObservedRects[w.windowId] = Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10)

        manager.noteWindowClosed(w)

        XCTAssertTrue(manager.hiddenWindowIds.isEmpty)
        XCTAssertTrue(manager.explicitMemberIds.isEmpty)
        XCTAssertTrue(manager.excludedWindowIds.isEmpty)
        XCTAssertNil(manager.windowPositions[w.windowId])
        XCTAssertTrue(manager.memberFocusRecency.isEmpty)
        XCTAssertNil(manager.lastObservedRects[w.windowId])
    }
}
