import AppKit
import Common

struct EnableCommand: Command {
    let args: EnableCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        let prevState = TrayMenuModel.shared.isEnabled
        let newState: Bool = switch args.targetState.val {
            case .on: true
            case .off: false
            case .toggle: !TrayMenuModel.shared.isEnabled
        }
        if newState == prevState {
            switch args.failIfNoop {
                case true: return .fail
                case false:
                    let msg = newState
                        ? "Already enabled. Tip: use --fail-if-noop to exit with non-zero code"
                        : "Already disabled. Tip: use --fail-if-noop to exit with non-zero code"
                    return .succ(io.err(msg))
            }
        }

        TrayMenuModel.shared.isEnabled = newState
        if newState {
            for workspace in Workspace.all {
                for window in workspace.allLeafWindowsRecursive where window.isFloating {
                    window.lastFloatingSize = (try? await window.getAxSize(.nonCancellable)) ?? window.lastFloatingSize
                }
            }
            // Re-enabling brings hidden scratchpad windows back into the hidden container, parked off-screen.
            // Do this BEFORE the mode activation so the refresh cycle cannot lay out still-unparked windows.
            ScratchpadManager.shared.reparkHiddenAfterEnable()
            await activateMode_nonCancellable(mainModeId)
        } else {
            // Disabling only unhides hidden scratchpad windows for display; hidden state and positions are kept.
            ScratchpadManager.shared.unhideAllForDisplay()
            await activateMode_nonCancellable(nil)
        }
        return .succ
    }
}
