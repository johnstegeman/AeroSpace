@testable import AppBundle
import Common
import Foundation
import XCTest
import Testing

final class ListZonesTest: XCTestCase {
    private func decodeArray(_ json: String) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    }

    private func string(_ dict: [String: Any], _ key: String) throws -> String {
        try XCTUnwrap(dict[key] as? String)
    }

    private func bool(_ dict: [String: Any], _ key: String) throws -> Bool {
        try XCTUnwrap(dict[key] as? Bool)
    }

    private func int(_ dict: [String: Any], _ key: String) throws -> Int {
        try XCTUnwrap(dict[key] as? Int)
    }

    private func double(_ dict: [String: Any], _ key: String) throws -> Double {
        try XCTUnwrap(dict[key] as? Double)
    }

    func testParseListZonesCommand() {
        testParseSingleCommandSucc("list-zones", ListZonesCmdArgs(rawArgs: []))
        testParseSingleCommandSucc("list-zones --json", ListZonesCmdArgs(rawArgs: []).with(\.json, true))
        testParseSingleCommandSucc("list-zones --count", ListZonesCmdArgs(rawArgs: []).with(\.outputOnlyCount, true))
        assertEquals(parseCommand("list-zones --count --json").errorOrNil, "ERROR: Conflicting flags: --count, --json")
    }

    @MainActor
    func testListZonesOutputWithoutZones() async throws {
        setUpWorkspacesForTests()

        let result = try await ListZonesCommand(args: ListZonesCmdArgs(rawArgs: [])).run(.defaultEnv, .emptyStdin)
        let decoded = try decodeArray(result.stdout.joined())
        assertEquals(result.exitCode.rawValue, 0)
        XCTAssertTrue(decoded.isEmpty)
        assertEquals(result.stderr, [])
    }

    @MainActor
    func testListZonesOutputWithZones() async throws {
        setUpWorkspacesForTests()
        setTestMonitorsOverride([FakeMonitor.ultrawide])
        let workspace = globalFocus.workspace
        workspace.ensureZoneContainers(for: FakeMonitor.ultrawide)

        let left = workspace.zoneContainers["left"].orDie()
        let center = workspace.zoneContainers["center"].orDie()
        _ = TestWindow.new(id: 1, parent: left)
        let focusedWindow = TestWindow.new(id: 2, parent: center)
        assertTrue(focusedWindow.focusWindow())

        let result = try await ListZonesCommand(args: ListZonesCmdArgs(rawArgs: [])).run(.defaultEnv, .emptyStdin)
        let decoded = try decodeArray(result.stdout.joined())

        assertEquals(result.exitCode.rawValue, 0)
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(try string(decoded[0], "zone-id"), "left")
        XCTAssertEqual(try bool(decoded[0], "is-focused"), false)
        XCTAssertEqual(try int(decoded[0], "window-count"), 1)
        XCTAssertEqual(try string(decoded[1], "zone-id"), "center")
        XCTAssertEqual(try bool(decoded[1], "is-focused"), true)
        XCTAssertEqual(try int(decoded[1], "window-count"), 1)
        XCTAssertEqual(try string(decoded[2], "zone-id"), "right")
        XCTAssertEqual(try int(decoded[2], "window-count"), 0)
        XCTAssertEqual(try double(decoded[0], "visible-width"), 3440)
        XCTAssertEqual(try double(decoded[0], "visible-min-x"), 0)
        XCTAssertEqual(try double(decoded[0], "min-x"), 0, accuracy: 0.001)
        XCTAssertEqual(try double(decoded[0], "normalized-width"), 1.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(try double(decoded[1], "min-x"), 3440.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(try double(decoded[1], "width"), 3440.0 / 3.0, accuracy: 0.001)
        let totalNormalizedWidth = decoded
            .compactMap { try? double($0, "normalized-width") }
            .reduce(0, +)
        XCTAssertEqual(totalNormalizedWidth, 1.0, accuracy: 0.001)
        assertEquals(result.stderr, [])

        let countResult = try await ListZonesCommand(args: ListZonesCmdArgs(rawArgs: []).with(\.outputOnlyCount, true)).run(.defaultEnv, .emptyStdin)
        assertEquals(countResult.exitCode.rawValue, 0)
        assertEquals(countResult.stdout, ["3"])
        assertEquals(countResult.stderr, [])
    }
}
