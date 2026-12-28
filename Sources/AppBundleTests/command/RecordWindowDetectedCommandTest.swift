@testable import AppBundle
import Common
import Foundation
import XCTest

@MainActor
final class RecordWindowDetectedCommandTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testParse() {
        testParseCommandSucc("record-window-detected", RecordWindowDetectedCmdArgs(rawArgs: []))
        testParseCommandSucc(
            "record-window-detected --window-id 42 --dry-run",
            RecordWindowDetectedCmdArgs(rawArgs: []).with(\.windowId, 42).with(\.dryRun, true)
        )
    }

    func testDryRunPrintsSnippet() async throws {
        let tempConfig = makeTempConfig()
        configUrl = tempConfig

        let window = TestWindow.new(id: 1, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window.focusWindow()
        let env = CmdEnv.defaultEnv.with(\.commandSource, .hotkey)
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(env, .emptyStdin)

        let io = CmdIo(stdin: .emptyStdin)
        let result = try await RecordWindowDetectedCommand(args: RecordWindowDetectedCmdArgs(rawArgs: []).with(\.dryRun, true)).run(.defaultEnv, io)

        assertEquals(result, .succ)
        assertEquals(io.stdout, [
            """
            [[on-window-detected]]
            if.app-id = "bobko.AeroSpace.test-app"
            run = "layout floating"
            """
        ])
        XCTAssertTrue((try String(contentsOf: tempConfig, encoding: .utf8)).contains("[[on-window-detected]]") == false)
        XCTAssertTrue(window.isFloating)
    }

    func testWritesRuleAndReloadsConfig() async throws {
        let tempConfig = makeTempConfig()
        configUrl = tempConfig

        let workspace = Workspace.getOrCreate(byName: "a")
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        _ = window.focusWindow()
        let manualEnv = CmdEnv.defaultEnv.with(\.commandSource, .hotkey)

        _ = try await MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "b")).run(manualEnv, .emptyStdin)
        _ = window.focusWindow()
        _ = try await LayoutCommand(
            args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating]).with(\.windowId, window.windowId),
        ).run(manualEnv, .emptyStdin)

        let io = CmdIo(stdin: .emptyStdin)
        let result = try await RecordWindowDetectedCommand(args: RecordWindowDetectedCmdArgs(rawArgs: [])).run(.defaultEnv, io)

        assertEquals(result, .succ)
        XCTAssertTrue(io.stdout.first?.contains(tempConfig.path) == true)
        let updated = try String(contentsOf: tempConfig, encoding: .utf8)
        XCTAssertTrue(updated.contains("if.app-id = \"bobko.AeroSpace.test-app\""))
        XCTAssertTrue(updated.contains("run = [\"move-node-to-workspace b\", \"layout floating\"]"))
        assertEquals(config.onWindowDetected.last?.matcher.appId, "bobko.AeroSpace.test-app")
        assertEquals(config.onWindowDetected.last?.run.prettyDescription, "move-node-to-workspace b; layout floating")
        assertEquals(capturedWindowCommands(for: window), [])
    }

    func testDuplicateRuleDoesNotAppendAgain() async throws {
        let tempConfig = makeTempConfig()
        configUrl = tempConfig

        let window = TestWindow.new(id: 1, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window.focusWindow()
        let manualEnv = CmdEnv.defaultEnv.with(\.commandSource, .hotkey)
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(manualEnv, .emptyStdin)

        let command = RecordWindowDetectedCommand(args: RecordWindowDetectedCmdArgs(rawArgs: []))
        _ = try await command.run(.defaultEnv, .emptyStdin)
        let once = try String(contentsOf: tempConfig, encoding: .utf8)

        let window2 = TestWindow.new(id: 2, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window2.focusWindow()
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(manualEnv, .emptyStdin)

        let io = CmdIo(stdin: .emptyStdin)
        let result = try await command.run(.defaultEnv, io)

        assertEquals(result, .succ)
        assertEquals(try String(contentsOf: tempConfig, encoding: .utf8), once)
        assertEquals(io.stdout, ["record-window-detected: matching rule already exists in \(tempConfig.path)"])
        XCTAssertTrue(window.isFloating)
    }

    private func makeTempConfig() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aerospace-record-window-detected-\(UUID().uuidString).toml")
        try! String(contentsOf: defaultConfigUrl, encoding: .utf8).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
