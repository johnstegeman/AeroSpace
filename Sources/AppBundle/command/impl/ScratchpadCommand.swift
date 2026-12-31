import Common

struct ScratchpadCommand: Command {
    let args: ScratchpadCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        switch args.action.val {
            case .list:
                for line in ScratchpadManager.shared.listLines() {
                    io.out(line)
                }
                return .succ
            default:
                return .fail(io.err("scratchpad: not implemented"))
        }
    }
}
