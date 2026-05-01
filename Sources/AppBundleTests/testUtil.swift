@testable import AppBundle
import Common
import Foundation
import HotKey
import XCTest

let projectRoot: URL = {
    var url = URL(filePath: #filePath).absoluteURL
    check(FileManager.default.fileExists(atPath: url.path))
    while !FileManager.default.fileExists(atPath: url.appending(component: "Package.swift").path) {
        url.deleteLastPathComponent()
    }
    return url
}()

@MainActor
func setTestMonitorsOverride(_ monitors: [Monitor]?) {
    unsafe testMonitorsOverride = monitors
}

@MainActor
func setUpWorkspacesForTests() {
    ZoneMemory.shared = ZoneMemory(
        storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("aerospace-zone-memory-tests-\(UUID().uuidString).json")
    )
    config = defaultConfig
    configUrl = defaultConfigUrl
    config.enableNormalizationFlattenContainers = false // Make layout tests more predictable
    config.enableNormalizationOppositeOrientationForNestedContainers = false // Make layout tests more predictable
    config.defaultRootContainerOrientation = .horizontal // Make default layout predictable

    // Don't create any bindings and workspaces for tests
    config.modes = [mainModeId: Mode(bindings: [:])]
    config.persistentWorkspaces = []
    activeZonePresetName = nil
    activeMonitorProfileName = nil
    zonesDisabledByProfile = false
    monitorProfileManagedZoneLayout = false
    setTestMonitorsOverride(nil)
    resetMonitorAssignmentStateForTests()

    for workspace in Workspace.all {
        workspace.resetMonitorAssignmentForTests()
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
    check(Workspace.get(byName: "setUpWorkspacesForTests").focusWorkspace())
    Workspace.garbageCollectUnusedWorkspaces()
    check(focus.workspace.isEffectivelyEmpty)
    check(focus.workspace === Workspace.all.singleOrNil(), Workspace.all.map(\.description).joined(separator: ", "))
    check(mainMonitor.setActiveWorkspace(focus.workspace))

    TestApp.shared.focusedWindow = nil
    TestApp.shared.windows = []
    broadcastEventForTesting = nil
    resetCapturedWindowActionsForTests()
}

struct FakeMonitor: Monitor {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let rect: Rect
    let visibleRect: Rect
    let width: CGFloat
    let height: CGFloat
    let isMain: Bool

    init(width: CGFloat, height: CGFloat, topLeftX: CGFloat = 0, topLeftY: CGFloat = 0, name: String = "Fake", monitorAppKitNsScreenScreensId: Int = 1, isMain: Bool = false) {
        let rect = Rect(topLeftX: topLeftX, topLeftY: topLeftY, width: width, height: height)
        self.monitorAppKitNsScreenScreensId = monitorAppKitNsScreenScreensId
        self.name = name
        self.rect = rect
        visibleRect = rect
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

extension ParsedCmd {
    var errorOrNil: String? {
        return switch self {
            case .failure(let e): e.msg
            case .cmd, .help: nil
        }
    }

    var cmdOrDie: T { cmdOrNil ?? dieT("\(self)") }
}

func testParseCommandFail(_ command: String, msg expectedMsg: String, exitCode expectedExitCode: Int32, file: String = #filePath, line: Int = #line) {
    let parsed = parseCommand(command)
    switch parsed {
        case .cmd(let command): XCTFail("\(command) isn't supposed to be parcelable")
        case .help: die() // todo test help
        case .failure(let failure):
            assertEquals(failure, .init(expectedMsg, expectedExitCode), file: file, line: line)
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
    init(_ modifiers: NSEvent.ModifierFlags, _ keyCode: Key, _ commands: [any Command]) {
        let descriptionWithKeyNotation = modifiers.isEmpty
            ? keyCode.toString()
            : modifiers.toString() + "-" + keyCode.toString()
        self.init(modifiers, keyCode, commands, descriptionWithKeyNotation: descriptionWithKeyNotation)
    }
}
