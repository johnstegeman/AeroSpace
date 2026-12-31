@testable import AppBundle
import AppKit
import Common
import Foundation
import HotKey
import Testing

let projectRoot: URL = {
    var url = URL(filePath: #filePath).absoluteURL
    check(FileManager.default.fileExists(atPath: url.path))
    while !FileManager.default.fileExists(atPath: url.appending(component: ".git").path) {
        url.deleteLastPathComponent()
    }
    return url
}()

var name: String { Test.current.orDie().name }

extension Trait where Self == SerializedGloballyTrait {
    // todo: make tests parallel
    static var serializedGlobally: Self { SerializedGloballyTrait() }
}

struct SerializedGloballyTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    @concurrent func provideScope(for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void) async throws {
        try await runExclusively(function)
    }
}

@MainActor private var previousTestCompletion: Task<Void, Never>? = nil

// todo: that's a cool serialization trick AI came up with.
// - I need to think if I need to serialize refreshing sessions like this
// - I also need to understand how it relates to AwaitableOneTimeLatch
@MainActor private func runExclusively(_ body: @concurrent @Sendable () async throws -> Void) async throws {
    let previous = previousTestCompletion
    let (completion, completionContinuation) = AsyncStream.makeStream(of: Never.self)
    previousTestCompletion = Task.startUnstructured { for await _ in completion {} }
    defer { completionContinuation.finish() }
    await previous?.value
    try await body()
}

@MainActor
func setUpWorkspacesForTests() {
    config = defaultConfig
    configUrl = defaultConfigUrl
    config.enableNormalizationFlattenContainers = false // Make layout tests more predictable
    config.enableNormalizationOppositeOrientationForNestedContainers = false // Make layout tests more predictable
    config.defaultRootContainerOrientation = .horizontal // Make default layout predictable

    // Don't create any bindings and workspaces for tests
    config.modes = [mainModeId: Mode(bindings: [:])]
    config.persistentWorkspaces = []

    // Fork zone state
    ZoneMemory.shared = ZoneMemory(
        storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("aerospace-zone-memory-tests-\(UUID().uuidString).json")
    )
    activeZonePresetName = nil
    activeMonitorProfileName = nil
    zonesDisabledByProfile = false
    monitorProfileManagedZoneLayout = false
    setTestMonitorsOverride(nil)

    for workspace in Workspace.all {
        workspace.zoneContainers = [:]
        workspace.activeZoneProfile = nil
        workspace.savedRootOrientation = nil
        workspace.focusedZone = nil
        workspace.mruZones = []
        workspace.savedZoneWeights = nil
        workspace.focusModeZone = nil
        workspace.meetingModeSnapshot = nil
        workspace.activeZoneDefinitions = []
        for child in workspace.children {
            child.unbindFromParent()
        }
    }
    check(Workspace.getOrCreate(byName: "setUpWorkspacesForTests").focusWorkspace())
    Workspace.garbageCollectUnusedWorkspaces()
    check(globalFocus.workspace.isEffectivelyEmpty)
    check(globalFocus.workspace === Workspace.all.singleOrNil(), Workspace.all.map(\.description).joined(separator: ", "))
    check(mainMonitorInfo.setVisibleWorkspace(globalFocus.workspace))

    TestApp.shared.focusedWindow = nil
    TestApp.shared.windows = []

    global_layoutForNextDetectedWindow = nil
    broadcastEventForTesting = nil
    resetCapturedWindowActionsForTests()
}

extension ParsedCmd {
    var errorOrNil: String? {
        return switch self {
            case .failure(let e): e.msg
            case .cmd, .help: nil
        }
    }

    var cmdOrDie: T { cmdOrNil ?? dieT("\(self)") }
}

func testParseCommandFail(_ command: String, msg expectedMsg: String, exitCode expectedExitCode: Int32, sourceLocation: SourceLocation = #_sourceLocation) {
    let parsed = parseCommand(command)
    switch parsed {
        case .cmd(let command): Issue.record("\(command) isn't supposed to be parcelable")
        case .help: die() // todo test help
        case .failure(let failure):
            assertEquals(failure, .init(expectedMsg, expectedExitCode), sourceLocation: sourceLocation)
    }
}

extension WorkspaceCmdArgs {
    init(target: WorkspaceTarget, autoBackAndForth: Bool? = nil, wrapAround: Bool? = nil) {
        self = WorkspaceCmdArgs(rawArgs: [])
        self.target = .initialized(target)
        self._autoBackAndForth = autoBackAndForth
        self._wrapAround = wrapAround
    }
}

extension MoveNodeToWorkspaceCmdArgs {
    init(target: WorkspaceTarget, wrapAround: Bool? = nil) {
        self = MoveNodeToWorkspaceCmdArgs(rawArgs: [])
        self.target = .initialized(target)
        self._wrapAround = wrapAround
    }

    init(workspace: String) {
        self = MoveNodeToWorkspaceCmdArgs(rawArgs: [])
        self.target = .initialized(.direct(.parse(workspace).getOrDie()))
    }
}

extension HotkeyBinding {
    init(_ modifiers: NSEvent.ModifierFlags, _ keyCode: Key, _ commands: Shell<any Command>) {
        let descriptionWithKeyNotation = modifiers.isEmpty
            ? keyCode.toString()
            : modifiers.toString() + "-" + keyCode.toString()
        self.init(modifiers, keyCode, commands, descriptionWithKeyNotation: descriptionWithKeyNotation)
    }
}

extension FocusCommand {
    static func new(direction: CardinalDirection) -> FocusCommand {
        FocusCommand(args: FocusCmdArgs(rawArgs: [], cardinalOrDfsDirection: .direction(direction)))
    }
}

func parseCommand(_ raw: String) -> ParsedCmd<Shell<any Command>> { parseCommand(raw, allowExecAndForget: true, allowEval: true) }

@MainActor
func setTestMonitorsOverride(_ monitors: [MonitorInfo]?) {
    unsafe testMonitorInfosOverride = monitors
    rearrangeMonitors()
    lastKnownMonitorTopology = [] // Force gcMonitors to notice the change
}

func resetTestMonitorsOverride() {
    unsafe testMonitorInfosOverride = nil
}

struct FakeMonitor: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let rect: Rect
    let visibleRect: Rect
    let width: CGFloat
    let height: CGFloat
    let isMain: Bool

    init(width: CGFloat, height: CGFloat, topLeftX: CGFloat = 0, topLeftY: CGFloat = 0, name: String = "Fake", monitorAppKitNsScreenScreensId: Int = 1, isMain: Bool = false, visibleRect: Rect? = nil) {
        let rect = Rect(topLeftX: topLeftX, topLeftY: topLeftY, width: width, height: height)
        self.monitorAppKitNsScreenScreensId = monitorAppKitNsScreenScreensId
        self.name = name
        self.rect = rect
        self.visibleRect = visibleRect ?? rect
        self.width = width
        self.height = height
        self.isMain = isMain
    }

    static var ultrawide: FakeMonitor {
        FakeMonitor(width: 3440, height: 1440, name: "AG493UG7R4", monitorAppKitNsScreenScreensId: 1, isMain: true)
    }

    static var standard: FakeMonitor {
        FakeMonitor(width: 1920, height: 1080, name: "Laptop", monitorAppKitNsScreenScreensId: 1, isMain: true)
    }
}

extension MonitorInfo {
    /// Fork tests use this to ask which workspace is visible on a monitor (upstream: Monitor.visibleWorkspace)
    @MainActor var activeWorkspace: Workspace {
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }
}

func parseSingleCommand(_ raw: String) -> any Command {
    let shell: Shell<any Command> = switch parseCommand(raw) {
        case .cmd(let shell): shell
        default: dieT("Can't parse command: \(raw)")
    }
    return switch shell {
        case .cmd(let command): command
        default: dieT("Expected a single command, got: \(shell)")
    }
}
