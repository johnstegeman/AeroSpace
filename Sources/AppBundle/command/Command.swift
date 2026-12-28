import AppKit
import Common

protocol Command: AeroAny, Equatable, Sendable {
    associatedtype T: CmdArgs

    var args: T { get }
    @MainActor
    func run(_ env: CmdEnv, _ io: CmdIo) async -> T.ExitCodeType

    /// We should reset closedWindowsCache when the command can potentially change the tree
    var shouldResetClosedWindowsCache: Bool { get }
}

extension Command {
    static func == (lhs: Self, rhs: Self) -> Bool {
        return lhs.args.equals(rhs.args)
    }

    nonisolated func equals(_ other: any Command) -> Bool {
        (other as? Self).flatMap { self == $0 } ?? false
    }
}

extension Command {
    var info: CmdStaticInfo { T.info }
}

extension Command {
    @MainActor
    @discardableResult
    func run(_ env: CmdEnv, _ stdin: consuming CmdStdin) async -> CmdResult {
        return await Shell.cmd(self).run(env, stdin)
    }
}

private func commandTelemetryPayload(_ command: any Command, _ env: CmdEnv) -> [String: TelemetryValue] {
    var payload: [String: TelemetryValue] = [
        "command": .string(command.info.kind.rawValue),
        "description": .string(String(describing: command)),
    ]
    if let commandSource = env.commandSource {
        payload["commandSource"] = .string(commandSource.rawValue)
        payload["commandIsAutomation"] = .bool(commandSource != .hotkey && commandSource != .trayMenu && commandSource != .cli)
    }
    if let windowId = env.windowId {
        payload["windowId"] = .int(Int(windowId.rawId))
    }
    if let workspaceName = env.workspaceName {
        payload["workspace"] = .string(workspaceName)
    }
    return payload
}
