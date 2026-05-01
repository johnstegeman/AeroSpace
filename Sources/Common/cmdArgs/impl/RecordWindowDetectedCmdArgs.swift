public struct RecordWindowDetectedCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .recordWindowDetected,
        allowInConfig: false,
        help: record_window_detected_help_generated,
        flags: [
            "--window-id": windowIdSubArgParser(),
            "--dry-run": trueBoolFlag(\.dryRun),
        ],
        posArgs: [],
    )

    public var dryRun: Bool = false
}
