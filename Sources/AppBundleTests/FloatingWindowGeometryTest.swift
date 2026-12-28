@testable import AppBundle
import Common
import AppKit
import XCTest
import Testing

@MainActor
final class FloatingWindowGeometryTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    func testRefreshLastFloatingSizeUsesCurrentRect() {
        let window = TestWindow.new(
            id: 1,
            parent: globalFocus.workspace.floatingWindowsContainer,
            rect: Rect(topLeftX: 40, topLeftY: 320, width: 240, height: 120),
        )
        window.lastFloatingSize = CGSize(width: 240, height: 360)

        window.refreshLastFloatingSize(from: Rect(topLeftX: 40, topLeftY: 320, width: 240, height: 120))

        XCTAssertEqual(window.lastFloatingSize?.width ?? 0, 240, accuracy: 0.001)
        XCTAssertEqual(window.lastFloatingSize?.height ?? 0, 120, accuracy: 0.001)
    }

    func testRestoreFloatingWindowTopLeftClampsWithRefreshedSizeInsteadOfStaleSize() {
        let workspaceRect = Rect(topLeftX: 0, topLeftY: 30, width: 1440, height: 900)
        let proportionalPosition = Point(x: 0.4, y: 0.9)
        let staleSize = CGSize(width: 240, height: 320)

        let window = TestWindow.new(
            id: 2,
            parent: globalFocus.workspace.floatingWindowsContainer,
            rect: Rect(topLeftX: 100, topLeftY: 760, width: 240, height: 120),
        )
        window.lastFloatingSize = staleSize

        let staleTopLeft = restoreFloatingWindowTopLeft(
            proportionalPosition: proportionalPosition,
            in: workspaceRect,
            windowSize: window.lastFloatingSize,
        )

        window.refreshLastFloatingSize(from: Rect(topLeftX: 100, topLeftY: 760, width: 240, height: 120))

        let refreshedTopLeft = restoreFloatingWindowTopLeft(
            proportionalPosition: proportionalPosition,
            in: workspaceRect,
            windowSize: window.lastFloatingSize,
        )

        XCTAssertEqual(staleTopLeft.y, 610, accuracy: 0.001)
        XCTAssertEqual(refreshedTopLeft.y, 810, accuracy: 0.001)
    }

    func testFloatingWindowProportionalPositionRoundTripsWithinWorkspaceRect() {
        let workspaceRect = Rect(topLeftX: 0, topLeftY: 30, width: 5120, height: 1329)
        let windowRect = Rect(topLeftX: 180, topLeftY: 910, width: 360, height: 220)

        let proportionalPosition = floatingWindowProportionalPosition(
            of: windowRect.topLeftCorner,
            in: workspaceRect,
        )
        let restoredTopLeft = restoreFloatingWindowTopLeft(
            proportionalPosition: proportionalPosition,
            in: workspaceRect,
            windowSize: windowRect.size,
        )

        XCTAssertEqual(restoredTopLeft.x, windowRect.topLeftX, accuracy: 0.001)
        XCTAssertEqual(restoredTopLeft.y, windowRect.topLeftY, accuracy: 0.001)
    }
}
