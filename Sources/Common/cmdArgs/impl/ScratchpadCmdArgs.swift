public struct ScratchpadCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .scratchpad,
        help: scratchpad_help_generated,
        flags: [
            "--all": trueBoolFlag(\.all),
        ],
        posArgs: [
            newMandatoryPosArgParser(\.action, parseScratchpadAction, placeholder: Action.unionLiteral),
            ArgParser(\.appId, upcastArgParserFun(parseScratchpadBundleId)),
        ],
    )

    public var action: Lateinit<Action> = .uninitialized
    public var appId: String? = nil
    public var all: Bool = false

    public enum Action: String, CaseIterable, Sendable {
        case move, show, toggle, summon, remove, hide, list
    }
}

func parseScratchpadCmdArgs(_ args: StrArrSlice) -> ParsedCmd<ScratchpadCmdArgs> {
    parseSpecificCmdArgs(ScratchpadCmdArgs(rawArgs: args), args)
        .flatMap { raw in
            switch raw.action.val {
                case .show, .toggle, .summon:
                    if raw.appId == nil {
                        return .failure("ERROR: Argument '<bundle-id>' is mandatory")
                    }
                    if raw.all {
                        return .failure("ERROR: --all is only supported by 'scratchpad hide'")
                    }
                    return .cmd(raw)
                case .move:
                    if raw.all {
                        return .failure("ERROR: --all is only supported by 'scratchpad hide'")
                    }
                    return .cmd(raw)
                case .hide:
                    if raw.appId != nil {
                        return .failure("ERROR: 'scratchpad hide' doesn't accept <bundle-id>")
                    }
                    if !raw.all {
                        return .failure("ERROR: hide requires --all")
                    }
                    return .cmd(raw)
                case .list, .remove:
                    if raw.appId != nil {
                        return .failure("ERROR: 'scratchpad \(raw.action.val.rawValue)' doesn't accept <bundle-id>")
                    }
                    if raw.all {
                        return .failure("ERROR: --all is only supported by 'scratchpad hide'")
                    }
                    return .cmd(raw)
            }
        }
}

private func parseScratchpadAction(i: PosArgParserInput) -> ParsedCliArgs<ScratchpadCmdArgs.Action> {
    .init(parseEnum(i.arg, ScratchpadCmdArgs.Action.self), advanceBy: 1)
}

private func parseScratchpadBundleId(i: PosArgParserInput) -> ParsedCliArgs<String> {
    .succ(i.arg, advanceBy: 1)
}
