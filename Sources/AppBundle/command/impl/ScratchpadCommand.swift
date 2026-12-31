import Common

struct ScratchpadCommand: Command {
    let args: ScratchpadCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        switch args.action.val {
            case .list:
                for line in ScratchpadManager.shared.listLines() {
                    io.out(line)
                }
                return .succ
            case .move:
                return await move(env, io)
            default:
                return .fail(io.err("scratchpad: not implemented"))
        }
    }

    @MainActor
    private func move(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        let manager = ScratchpadManager.shared
        let origin = manager.resolvedOrigin(env)
        if let appId = args.appId {
            let shown = manager.actableMembers(forApp: appId).filter { !manager.isHidden($0) }
            guard !shown.isEmpty else {
                return .fail(io.err("scratchpad: no member windows for \(appId)"))
            }
            for window in shown {
                _ = await manager.hideMember(window, origin: origin, event: "scratchpad.moved")
            }
            return .succ
        }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        guard window.isFloating else { return .fail(io.err("scratchpad: window is not floating")) }
        manager.excludedWindowIds.remove(window.windowId)
        manager.explicitMemberIds.insert(window.windowId)
        _ = await manager.hideMember(window, origin: origin, event: "scratchpad.moved")
        return .succ
    }
}
