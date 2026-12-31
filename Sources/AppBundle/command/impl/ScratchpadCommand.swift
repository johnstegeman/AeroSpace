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
            case .show:
                return await show(env, io)
            case .toggle:
                return await toggle(env, io)
            case .summon:
                return await summon(env, io)
            case .remove:
                return await remove(env, io)
            case .hide:
                return await hide(env, io)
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

    @MainActor
    private func show(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let appId = args.appId else { return .fail(io.err("scratchpad: <bundle-id> is mandatory")) }
        let manager = ScratchpadManager.shared
        return report(await manager.showApp(appId, origin: manager.resolvedOrigin(env)), appId: appId, io: io)
    }

    @MainActor
    private func toggle(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let appId = args.appId else { return .fail(io.err("scratchpad: <bundle-id> is mandatory")) }
        return report(await ScratchpadManager.shared.toggleApp(appId, origin: .toggle), appId: appId, io: io)
    }

    @MainActor
    private func summon(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let appId = args.appId else { return .fail(io.err("scratchpad: <bundle-id> is mandatory")) }
        return report(await ScratchpadManager.shared.summonApp(appId, origin: .summon), appId: appId, io: io)
    }

    @MainActor
    private func remove(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        await ScratchpadManager.shared.removeFromScratchpad(window)
        return .succ
    }

    @MainActor
    private func hide(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard args.all else { return .fail(io.err("ERROR: hide requires --all")) }
        let manager = ScratchpadManager.shared
        await manager.hideAllShowing(origin: manager.resolvedOrigin(env))
        return .succ
    }
    @MainActor
    private func report(_ result: BinaryExitCode, appId: String, io: CmdIo) -> BinaryExitCode {
        result.rawValue == EXIT_CODE_ZERO ? .succ : .fail(io.err("scratchpad: no member windows for \(appId)"))
    }
}
