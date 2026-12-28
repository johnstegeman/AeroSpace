import Common

enum CommandSource: String, Sendable {
    case cli
    case hotkey
    case onWindowDetected = "on-window-detected"
    case onFocusChanged = "on-focus-changed"
    case onFocusedMonitorChanged = "on-focused-monitor-changed"
    case onModeChanged = "on-mode-changed"
    case onMonitorChanged = "on-monitor-changed"
    case afterStartupCommand = "after-startup-command"
    case trayMenu = "tray-menu"
}

struct CmdEnv: Sendable {
    var windowId: OpaqueWindowId? = nil
    var workspaceName: String? = nil
    var quitServerRequestRef: QuitServerRequest? = nil
    var commandSource: CommandSource? = nil

    static let defaultEnv: CmdEnv = .init()

    consuming func withFocus(_ focus: LiveFocus) -> Self {
        return switch globalFocus.asLeaf {
            case .window(let wd): withWindowId(wd.windowId)
            case .emptyWorkspace(let ws): withWorkspaceName(ws.name)
        }
    }

    consuming func withWindowId(_ windowId: OpaqueWindowId) -> CmdEnv {
        self.windowId = windowId
        self.workspaceName = nil
        return self
    }

    consuming func withWorkspaceName(_ workspaceName: String) -> CmdEnv {
        self.windowId = nil
        self.workspaceName = workspaceName
        return self
    }

    var asMap: [String: String] {
        var result = [String: String]()
        if let windowId {
            result[AEROSPACE_WINDOW_ID] = windowId.description
        }
        if let workspaceName {
            result[AEROSPACE_WORKSPACE] = workspaceName.description
        }
        return result
    }
}

final class QuitServerRequest: Sendable {
    @MainActor var isRequested = false
    init() {}
}
