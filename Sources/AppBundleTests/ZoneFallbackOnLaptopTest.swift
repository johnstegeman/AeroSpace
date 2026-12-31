@testable import AppBundle
import XCTest
import Testing

@MainActor
final class ZoneFallbackOnLaptopTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    private func makeLaptop(topLeftX: CGFloat = 3440, visibleHeight: CGFloat? = nil) -> FakeMonitor {
        let rect = Rect(topLeftX: topLeftX, topLeftY: 0, width: 1920, height: 1080)
        return FakeMonitor(
            width: 1920,
            height: 1080,
            topLeftX: topLeftX,
            name: "Laptop",
            monitorAppKitNsScreenScreensId: 2,
            visibleRect: visibleHeight.map { Rect(topLeftX: topLeftX, topLeftY: 0, width: 1920, height: $0) } ?? rect,
        )
    }

    func testGcMonitorsAfterUnpluggingUltrawideDropsZonesAndShowsFocusedWindowInAccordion() async throws {
        let ultrawide = FakeMonitor.ultrawide
        let laptop = makeLaptop(visibleHeight: 1000) // the Dock takes the bottom 80pt
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([ultrawide, laptop])
        XCTAssertTrue(ultrawide.setVisibleWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())

        workspace.ensureZoneContainers(for: ultrawide)
        let leftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        let centerZone = try XCTUnwrap(workspace.zoneContainers["center"])
        let browser = TestWindow.new(
            id: 1,
            parent: leftZone,
            rect: Rect(topLeftX: 40, topLeftY: 40, width: 320, height: 200),
        )
        let slack = TestWindow.new(
            id: 2,
            parent: centerZone,
            rect: Rect(topLeftX: 400, topLeftY: 40, width: 320, height: 200),
        )
        let messages = TestWindow.new(
            id: 3,
            parent: workspace.floatingWindowsContainer,
            rect: Rect(topLeftX: 100, topLeftY: 100, width: 300, height: 400),
        )
        // Floating windows keep their absolute frame: this one is off-screen and too tall for the laptop
        let outlook = TestWindow.new(
            id: 4,
            parent: workspace.floatingWindowsContainer,
            rect: Rect(topLeftX: 3440 + 2500, topLeftY: 100, width: 600, height: 1200),
        )
        XCTAssertTrue(browser.focusWindow())

        setTestMonitorsOverride([laptop])
        XCTAssertTrue(laptop.setVisibleWorkspace(workspace))
        await gcMonitors()

        XCTAssertTrue(workspace.isVisible)
        XCTAssertTrue(workspace.zoneContainers.isEmpty)
        let root = workspace.rootTilingContainer
        XCTAssertEqual(root.layout, .accordion)
        XCTAssertEqual(root.children.count, 2)
        XCTAssertTrue(root.children.contains { $0 === browser })
        XCTAssertTrue(root.children.contains { $0 === slack })
        XCTAssertFalse(root.children.contains { $0 === messages })
        XCTAssertTrue(messages.parent === workspace.floatingWindowsContainer)
        XCTAssertTrue(root.mostRecentInhabitedChild === browser, "The focused window must be the accordion's front window")

        // Floating windows are pulled back into the usable screen area and shrunk to fit
        let outlookAxRect = try await outlook.getAxRect(.cancellable)
        let outlookRect = try XCTUnwrap(outlookAxRect)
        XCTAssertEqual(outlookRect.width, 600, accuracy: 0.001)
        XCTAssertEqual(outlookRect.height, laptop.visibleRect.height, accuracy: 0.001)
        XCTAssertEqual(outlookRect.maxX, laptop.visibleRect.maxX, accuracy: 0.001)
        XCTAssertEqual(outlookRect.minY, laptop.visibleRect.minY, accuracy: 0.001)
        let messagesAxRect = try await messages.getAxRect(.cancellable)
        let messagesRect = try XCTUnwrap(messagesAxRect)
        XCTAssertGreaterThanOrEqual(messagesRect.minX, laptop.visibleRect.minX)
        XCTAssertLessThanOrEqual(messagesRect.maxX, laptop.visibleRect.maxX)

        try await workspace.layoutWorkspace()
        let browserAxRect = try await browser.getAxRect(.cancellable)
        let browserRect = try XCTUnwrap(browserAxRect)
        XCTAssertEqual(browserRect.height, laptop.visibleRect.height - 1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(browserRect.maxY, laptop.visibleRect.maxY)
        XCTAssertGreaterThanOrEqual(browserRect.width, laptop.visibleRect.width - 2 * CGFloat(config.accordionPadding))
        XCTAssertEqual(messages.parent === workspace.floatingWindowsContainer, true)
    }

    func testGcMonitorsRestoresNamedZonesWhenUltrawideReturns() async throws {
        let ultrawide = FakeMonitor.ultrawide
        let laptop = FakeMonitor.standard // same origin (0, 0): the lid-closed unplug and replug
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([ultrawide])
        XCTAssertTrue(ultrawide.setVisibleWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())

        workspace.ensureZoneContainers(for: ultrawide)
        let leftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        let window = TestWindow.new(
            id: 2,
            parent: leftZone,
            rect: Rect(topLeftX: 40, topLeftY: 40, width: 320, height: 200),
        )
        XCTAssertTrue(window.focusWindow())

        unsafe testMonitorInfosOverride = [laptop]
        await gcMonitors()
        XCTAssertTrue(workspace.zoneContainers.isEmpty)

        unsafe testMonitorInfosOverride = [ultrawide]
        await gcMonitors()

        let namedZones = workspace.rootTilingContainer.children.compactMap { $0 as? TilingContainer }
        XCTAssertEqual(namedZones.count, 3)
        XCTAssertEqual(workspace.zoneContainers.count, 3)
        XCTAssertTrue(namedZones.allSatisfy { container in
            workspace.zoneContainers.values.contains(where: { $0 === container })
        })
        let restoredLeftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        XCTAssertTrue(try XCTUnwrap(window.parent as? TilingContainer) === restoredLeftZone)
    }

    func testSameOriginOneToOneSwapPicksUpTheNewScreen() async throws {
        let ultrawide = FakeMonitor.ultrawide
        let laptop = FakeMonitor.standard // same origin (0, 0), same count: the lid-closed unplug
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([ultrawide])
        XCTAssertTrue(ultrawide.setVisibleWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())
        workspace.ensureZoneContainers(for: ultrawide)
        let leftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        let window = TestWindow.new(
            id: 1,
            parent: leftZone,
            rect: Rect(topLeftX: 40, topLeftY: 40, width: 320, height: 200),
        )
        XCTAssertTrue(window.focusWindow())

        // NSScreen now reports the laptop screen: one screen before, one screen after, same origin.
        // Nothing calls rearrangeMonitors() by hand.
        unsafe testMonitorInfosOverride = [laptop]
        await gcMonitors()

        XCTAssertEqual(workspace.workspaceMonitorInfo.name, "Laptop")
        XCTAssertEqual(workspace.workspaceMonitorInfo.visibleRect.width, laptop.visibleRect.width)
        XCTAssertTrue(workspace.zoneContainers.isEmpty)
        XCTAssertEqual(workspace.rootTilingContainer.layout, .accordion)
        XCTAssertTrue(window.parent === workspace.rootTilingContainer)
    }

    func testScreenGeometryOverrideIsDroppedWhenAppKitReadingChanges() {
        let stale = ScreenGeometry(
            name: "Laptop", monitorId: 1, isMain: true,
            x: 0, y: 0, width: 1728, height: 1117,
            visibleX: 0, visibleY: 33, visibleWidth: 1728, visibleHeight: 1084,
        )
        let fresh = ScreenGeometry(
            name: "Laptop", monitorId: 1, isMain: true,
            x: 0, y: 0, width: 1728, height: 1117,
            visibleX: 0, visibleY: 33, visibleWidth: 1728, visibleHeight: 1007,
        )
        defer { screenGeometryOverride = nil }
        screenGeometryOverride = ScreenGeometryOverride(geometries: [fresh], appKitGeometries: [stale])

        XCTAssertEqual(
            monitorGeometriesWithOverride(appKit: [stale]),
            [fresh],
            "The override wins while AppKit still reads the screens from before the Dock moved",
        )
        XCTAssertNotNil(screenGeometryOverride)

        XCTAssertEqual(
            monitorGeometriesWithOverride(appKit: [fresh]),
            [fresh],
            "AppKit caught up: the override is dropped, AppKit's reading wins",
        )
        XCTAssertNil(screenGeometryOverride)
    }

    func testVisibleRectOnlyChangeRelaysOutWindows() async throws {
        let dockless = FakeMonitor(width: 1920, height: 1080, name: "Laptop", isMain: true)
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([dockless])
        XCTAssertTrue(dockless.setVisibleWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())
        let window = TestWindow.new(
            id: 1,
            parent: workspace.rootTilingContainer,
            rect: Rect(topLeftX: 100, topLeftY: 100, width: 500, height: 500),
        )
        XCTAssertTrue(window.focusWindow())
        try await workspace.layoutWorkspace()
        let beforeAxRect = try await window.getAxRect(.cancellable)
        let before = try XCTUnwrap(beforeAxRect)
        XCTAssertEqual(before.height, dockless.visibleRect.height - 1, accuracy: 0.001)

        // The Dock appears at the bottom: the screen keeps its size, only the usable area shrinks.
        let withDock = FakeMonitor(
            width: 1920,
            height: 1080,
            name: "Laptop",
            isMain: true,
            visibleRect: Rect(topLeftX: 0, topLeftY: 25, width: 1920, height: 985),
        )
        unsafe testMonitorInfosOverride = [withDock]
        await gcMonitors()
        try await workspace.layoutWorkspace()

        XCTAssertEqual(workspace.workspaceMonitorInfo.visibleRect.height, withDock.visibleRect.height)
        let afterAxRect = try await window.getAxRect(.cancellable)
        let after = try XCTUnwrap(afterAxRect)
        XCTAssertEqual(after.height, withDock.visibleRect.height - 1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(after.maxY, withDock.visibleRect.maxY)
    }
}
