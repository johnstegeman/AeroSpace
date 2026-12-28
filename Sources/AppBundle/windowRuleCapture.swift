import Common
import Foundation

private struct CapturedWindowAction {
    let command: String
    let recordedAt: Date
}

@MainActor
private var capturedWindowActions: [OpaqueWindowId: [CapturedWindowAction]] = [:]

private let captureTtl: TimeInterval = 120
private let captureLimit = 8

@MainActor
func recordCapturedWindowAction(_ command: String, for windowOrNil: Window?, env: CmdEnv) {
    guard let window = windowOrNil else { return }
    guard let appId = window.app.rawAppBundleId, !appId.isEmpty else { return }
    if let source = env.commandSource, !source.isManualForWindowRuleCapture {
        return
    }
    pruneCapturedWindowActions()
    var history = capturedWindowActions[window.windowId] ?? []
    if history.last?.command != command {
        history.append(CapturedWindowAction(command: command, recordedAt: .now))
    }
    capturedWindowActions[window.windowId] = Array(history.suffix(captureLimit))
}

@MainActor
func capturedWindowCommands(for window: Window) -> [String] {
    pruneCapturedWindowActions()
    return capturedWindowActions[window.windowId, default: []].map(\.command)
}

@MainActor
func clearCapturedWindowActions(for window: Window) {
    capturedWindowActions.removeValue(forKey: window.windowId)
}

@MainActor
func resetCapturedWindowActionsForTests() {
    capturedWindowActions = [:]
}

@MainActor
private func pruneCapturedWindowActions() {
    let cutoff = Date.now.addingTimeInterval(-captureTtl)
    capturedWindowActions = capturedWindowActions.compactMapValues { history in
        let filtered = history.filter { $0.recordedAt >= cutoff }
        return filtered.isEmpty ? nil : filtered
    }
}

extension CommandSource {
    fileprivate var isManualForWindowRuleCapture: Bool {
        switch self {
            case .cli, .hotkey, .trayMenu:
                true
            case .onWindowDetected, .onFocusChanged, .onFocusedMonitorChanged, .onModeChanged, .onMonitorChanged, .afterStartupCommand:
                false
        }
    }
}
