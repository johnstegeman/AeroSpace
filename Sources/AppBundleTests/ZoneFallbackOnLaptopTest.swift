@testable import AppBundle
import XCTest

@MainActor
final class ZoneFallbackOnLaptopTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    func testGcMonitorsPreservesZoneGeometryAsAnonymousContainersOnLaptop() async throws {
        let ultrawide = FakeMonitor.ultrawide
        let laptop = FakeMonitor(width: 1920, height: 1080, topLeftX: 3440, name: "Laptop", monitorAppKitNsScreenScreensId: 2)
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([ultrawide, laptop])
        XCTAssertTrue(ultrawide.setActiveWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())

        workspace.ensureZoneContainers(for: ultrawide)
        let leftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        let window = TestWindow.new(
            id: 1,
            parent: leftZone,
            rect: Rect(topLeftX: 40, topLeftY: 40, width: 320, height: 200),
        )

        setTestMonitorsOverride([laptop])
        await gcMonitors()

        XCTAssertTrue(workspace.zoneContainers.isEmpty)

        let anonymousContainers = workspace.rootTilingContainer.children.compactMap { $0 as? TilingContainer }
        XCTAssertEqual(anonymousContainers.count, 3)
        XCTAssertTrue(anonymousContainers.allSatisfy(\.isZoneContainer))
        XCTAssertTrue(try XCTUnwrap(window.parent as? TilingContainer) === anonymousContainers[0])
        XCTAssertTrue(anonymousContainers[1].children.isEmpty)
        XCTAssertTrue(anonymousContainers[2].children.isEmpty)

        try await workspace.layoutWorkspace()
        let laptopRect = try await window.getAxRect()
        XCTAssertLessThan(try XCTUnwrap(laptopRect).width, laptop.visibleRect.width / 2)
    }

    func testGcMonitorsRestoresNamedZonesWhenUltrawideReturns() async throws {
        let ultrawide = FakeMonitor.ultrawide
        let laptop = FakeMonitor(width: 1920, height: 1080, topLeftX: 3440, name: "Laptop", monitorAppKitNsScreenScreensId: 2)
        let workspace = Workspace.getOrCreate(byName: "1")

        setTestMonitorsOverride([ultrawide, laptop])
        XCTAssertTrue(ultrawide.setActiveWorkspace(workspace))
        XCTAssertTrue(workspace.focusWorkspace())

        workspace.ensureZoneContainers(for: ultrawide)
        let leftZone = try XCTUnwrap(workspace.zoneContainers["left"])
        let window = TestWindow.new(
            id: 2,
            parent: leftZone,
            rect: Rect(topLeftX: 40, topLeftY: 40, width: 320, height: 200),
        )

        setTestMonitorsOverride([laptop])
        await gcMonitors()
        XCTAssertTrue(workspace.zoneContainers.isEmpty)

        setTestMonitorsOverride([ultrawide, laptop])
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
}
