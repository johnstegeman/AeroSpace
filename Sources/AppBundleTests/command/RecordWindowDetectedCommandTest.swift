@testable import AppBundle
import Common
import Foundation
import XCTest
import Testing

@MainActor
final class RecordWindowDetectedCommandTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testParse() {
        testParseSingleCommandSucc("record-window-detected", RecordWindowDetectedCmdArgs(rawArgs: []))
        testParseSingleCommandSucc(
            "record-window-detected --window-id 42 --dry-run",
            RecordWindowDetectedCmdArgs(rawArgs: []).with(\.windowId, 42).with(\.dryRun, true)
        )
    }

    func testDryRunPrintsSnippet() async throws {
        let tempConfig = makeTempConfig()
        configUrl = tempConfig

        let window = TestWindow.new(id: 1, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window.focusWindow()
        var env = CmdEnv.defaultEnv
        env.commandSource = .hotkey
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(env, .emptyStdin)

        let io = CmdIoImpl.emptyStdinIgnoringOut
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
        var manualEnv = CmdEnv.defaultEnv
        manualEnv.commandSource = .hotkey

        _ = try await MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "b")).run(manualEnv, .emptyStdin)
        _ = window.focusWindow()
        _ = try await LayoutCommand(
            args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating]).with(\.windowId, window.windowId),
        ).run(manualEnv, .emptyStdin)

        let io = CmdIoImpl.emptyStdinIgnoringOut
        let result = try await RecordWindowDetectedCommand(args: RecordWindowDetectedCmdArgs(rawArgs: [])).run(.defaultEnv, io)

        assertEquals(result, .succ)
        XCTAssertTrue(io.stdout.first?.contains(tempConfig.path) == true)
        let updated = try String(contentsOf: tempConfig, encoding: .utf8)
        XCTAssertTrue(updated.contains("if.app-id = \"bobko.AeroSpace.test-app\""))
        XCTAssertTrue(updated.contains("run = [\"move-node-to-workspace b\", \"layout floating\"]"))
        if case .legacy(let matcher)? = config.onWindowDetected.last?.matcher {
            assertEquals(matcher.appId, "bobko.AeroSpace.test-app")
        } else {
            XCTFail("expected legacy matcher")
        }
        assertEquals(config.onWindowDetected.last?.run.shellOfCommandsDescription, "move-node-to-workspace b; layout floating")
        assertEquals(capturedWindowCommands(for: window), [])
    }

    func testDuplicateRuleDoesNotAppendAgain() async throws {
        let tempConfig = makeTempConfig()
        configUrl = tempConfig

        let window = TestWindow.new(id: 1, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window.focusWindow()
        var manualEnv = CmdEnv.defaultEnv
        manualEnv.commandSource = .hotkey
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(manualEnv, .emptyStdin)

        let command = RecordWindowDetectedCommand(args: RecordWindowDetectedCmdArgs(rawArgs: []))
        _ = try await command.run(.defaultEnv, .emptyStdin)
        let once = try String(contentsOf: tempConfig, encoding: .utf8)

        let window2 = TestWindow.new(id: 2, parent: Workspace.getOrCreate(byName: "a").rootTilingContainer)
        _ = window2.focusWindow()
        _ = try await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])).run(manualEnv, .emptyStdin)

        let io = CmdIoImpl.emptyStdinIgnoringOut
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
