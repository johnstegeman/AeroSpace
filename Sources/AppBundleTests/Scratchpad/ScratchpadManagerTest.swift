@testable import AppBundle
import Common
import XCTest
import Testing

@MainActor final class ScratchpadManagerTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        ScratchpadManager.shared = ScratchpadManager(store: ScratchpadStore(storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-manager-\(UUID().uuidString).json")))
    }
    func testParseScratchpadCommands() {
        testParseSingleCommandSucc("scratchpad toggle com.tinyspeck.slackmacgap", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.toggle)).with(\.appId, "com.tinyspeck.slackmacgap"))
        testParseSingleCommandSucc("scratchpad move", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.move)))
        testParseSingleCommandSucc("scratchpad hide --all", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.hide)).with(\.all, true))
        testParseSingleCommandSucc("scratchpad remove", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.remove)))
        testParseCommandFail("scratchpad toggle", msg: "ERROR: Argument '<bundle-id>' is mandatory", exitCode: 2)
        testParseCommandFail("scratchpad toggle", msg: "ERROR: Argument '<bundle-id>' is mandatory", exitCode: 2)
        testParseCommandFail("scratchpad hide", msg: "ERROR: hide requires --all", exitCode: 2)

        testParseSingleCommandSucc("scratchpad show com.example.app", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.show)).with(\.appId, "com.example.app"))
        testParseSingleCommandSucc("scratchpad summon com.example.app", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.summon)).with(\.appId, "com.example.app"))
        testParseSingleCommandSucc("scratchpad list", ScratchpadCmdArgs(rawArgs: []).with(\.action, .initialized(.list)))
        testParseCommandFail("scratchpad show", msg: "ERROR: Argument '<bundle-id>' is mandatory", exitCode: 2)
        testParseCommandFail("scratchpad list com.example.app", msg: "ERROR: 'scratchpad list' doesn't accept <bundle-id>", exitCode: 2)
        testParseCommandFail("scratchpad move --all", msg: "ERROR: --all is only supported by 'scratchpad hide'", exitCode: 2)
        testParseCommandFail("scratchpad show --all com.example.app", msg: "ERROR: --all is only supported by 'scratchpad hide'", exitCode: 2)
    }
    func testMembershipAndList() {
        config.scratchpad.appIds = ["com.tinyspeck.slackmacgap"]
        let ws = globalFocus.workspace
        let slack = TestApp(bundleId: "com.tinyspeck.slackmacgap")
        let textEdit = TestApp(bundleId: "com.apple.TextEdit")
        let floating = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer, app: slack, rect: Rect(topLeftX: 10, topLeftY: 10, width: 300, height: 200))
        let tiled = TestWindow.new(id: 2, parent: ws.rootTilingContainer, app: slack, rect: Rect(topLeftX: 0, topLeftY: 0, width: 300, height: 200))
        let unlisted = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, app: textEdit, rect: Rect(topLeftX: 20, topLeftY: 20, width: 300, height: 200))
        let m = ScratchpadManager.shared
        XCTAssertEqual(m.actableMembers(forApp: "com.tinyspeck.slackmacgap").map(\.windowId), [floating.windowId])
        XCTAssertEqual(m.actableMembers(forApp: "com.apple.TextEdit"), [])
        m.explicitMemberIds.insert(unlisted.windowId)
        XCTAssertEqual(m.actableMembers(forApp: "com.apple.TextEdit").map(\.windowId), [unlisted.windowId])
        XCTAssertEqual(m.listLines(), ["com.apple.TextEdit 3 shown", "com.tinyspeck.slackmacgap 1 shown"])
        _ = tiled
    }
    func testHiddenWindowIsFindableByGetAndReportedHidden() {
        let window = TestWindow.new(id: 7, parent: macosScratchpadWindowsContainer)
        defer { window.unbindFromParent() }
        ScratchpadManager.shared.hiddenWindowIds.insert(window.windowId)
        XCTAssertTrue(Window.get(byId: window.windowId) === window)
        XCTAssertTrue(ScratchpadManager.shared.isHidden(window))
    }
}
