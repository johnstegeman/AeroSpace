import Common
import Foundation

struct RecordWindowDetectedCommand: Command {
    let args: RecordWindowDetectedCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    @MainActor
    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        guard let appId = window.app.rawAppBundleId, !appId.isEmpty else {
            return .fail(io.err("record-window-detected: focused window has no app bundle ID"))
        }
        let commands = capturedWindowCommands(for: window)
        guard !commands.isEmpty else {
            return .fail(io.err("record-window-detected: no recent supported manual window actions were captured for this window"))
        }

        let callback: WindowDetectedCallback
        do {
            callback = try buildWindowDetectedCallback(appId: appId, commands: commands)
        } catch {
            return .fail(io.err(error.localizedDescription))
        }
        let targetUrl: URL
        switch resolveWritableConfigUrlForRecordedRule() {
            case .success(let url): targetUrl = url
            case .failure(let error): return .fail(io.err(error))
        }

        let initialContent: String
        switch loadConfigTextForRecordedRule(at: targetUrl) {
            case .success(let content): initialContent = content
            case .failure(let error): return .fail(io.err(error))
        }
        if callbackAlreadyExists(in: initialContent, callback: callback) {
            return .succ(io.out("record-window-detected: matching rule already exists in \(targetUrl.path)"))
        }

        let snippet = renderWindowDetectedSnippet(appId: appId, commands: commands)
        if args.dryRun {
            return .succ(io.out(snippet))
        }

        let updatedContent = initialContent.trimmedTrailingNewlines + "\n\n" + snippet + "\n"
        do {
            try FileManager.default.createDirectory(at: targetUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updatedContent.write(to: targetUrl, atomically: true, encoding: .utf8)
        } catch {
            return .fail(io.err("record-window-detected: failed to write \(targetUrl.path): \(error.localizedDescription)"))
        }

        var stdout = "Appended window-detected rule to \(targetUrl.path)\n"
        let reloadResult = await reloadConfig_nonCancellable(args: ReloadConfigCmdArgs(rawArgs: []), forceConfigUrl: targetUrl)
        if reloadResult.isOk {
            stdout += reloadResult.stdout
            clearCapturedWindowActions(for: window)
            if !stdout.isEmpty {
                io.out(stdout.trimmedTrailingNewlines)
            }
            return .succ
        } else {
            io.err((stdout + reloadResult.stderr).trimmedTrailingNewlines)
            return .fail
        }
    }
}

@MainActor
private func buildWindowDetectedCallback(appId: String, commands: [String]) throws -> WindowDetectedCallback {
    var callback = WindowDetectedCallback()
    var matcher = LegacyWindowDetectedCallbackMatcher()
    matcher.appId = appId
    callback.matcher = .legacy(matcher)
    var parsedCommands: [any Command] = []
    for raw in commands {
        switch parseCommand(raw, allowExecAndForget: true, allowEval: false).toResult() {
            case .success(let command):
                parsedCommands.append(command)
            case .failure:
                throw RecordWindowDetectedError.invalidCapturedCommand(raw)
        }
    }
    callback.rawRun = .newCompound(parsedCommands, Shell<any Command>.seq)
    return callback
}

@MainActor
private func callbackAlreadyExists(in rawToml: String, callback: WindowDetectedCallback) -> Bool {
    let parsed = parseConfig(rawToml)
    if !parsed.errors.isEmpty {
        return false
    }
    return parsed.config.onWindowDetected.contains(where: { $0 == callback })
}

@MainActor
private func resolveWritableConfigUrlForRecordedRule() -> Result<URL, String> {
    if configUrl != defaultConfigUrl {
        return .success(configUrl)
    }
    switch findCustomConfigUrl() {
        case .ambiguousConfigError(let candidates):
            let paths = candidates.map(\.path).joined(separator: "\n")
            return .failure("record-window-detected: several config files exist, resolve the ambiguity first:\n\(paths)")
        case .file(let url):
            return .success(url)
        case .noCustomConfigExists:
            return .success(FileManager.default.homeDirectoryForCurrentUser.appending(path: configDotfileName))
    }
}

@MainActor
private func loadConfigTextForRecordedRule(at targetUrl: URL) -> Result<String, String> {
    if FileManager.default.fileExists(atPath: targetUrl.path) {
        do {
            let content = try String(contentsOf: targetUrl, encoding: .utf8)
            let parsed = parseConfig(content)
            if parsed.errors.isEmpty {
                return .success(content)
            } else {
                return .failure("record-window-detected: can't update \(targetUrl.path) because it has config errors:\n\(parsed.errors.map(\.description(.error)).joined(separator: "\n"))")
            }
        } catch {
            return .failure("record-window-detected: failed to read \(targetUrl.path): \(error.localizedDescription)")
        }
    }
    do {
        return .success(try String(contentsOf: defaultConfigUrl, encoding: .utf8))
    } catch {
        return .failure("record-window-detected: failed to read default config template: \(error.localizedDescription)")
    }
}

private func renderWindowDetectedSnippet(appId: String, commands: [String]) -> String {
    let run: String
    if let only = commands.singleOrNil() {
        run = tomlStringLiteral(only)
    } else {
        run = "[\(commands.map(tomlStringLiteral).joined(separator: ", "))]"
    }
    return """
        [[on-window-detected]]
        if.app-id = \(tomlStringLiteral(appId))
        run = \(run)
        """
}

private func tomlStringLiteral(_ value: String) -> String {
    "\"" + value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\t", with: "\\t")
        .replacingOccurrences(of: "\r", with: "\\r") + "\""
}

private enum RecordWindowDetectedError: Error, LocalizedError {
    case invalidCapturedCommand(String)
}

extension RecordWindowDetectedError: LocalizedError {
    var errorDescription: String? {
        switch self {
            case .invalidCapturedCommand(let raw):
                "record-window-detected: captured command can't be written to config: \(raw)"
        }
    }
}

extension String {
    fileprivate var trimmedTrailingNewlines: String {
        var result = self
        while result.hasSuffix("\n") {
            result.removeLast()
        }
        return result
    }
}
