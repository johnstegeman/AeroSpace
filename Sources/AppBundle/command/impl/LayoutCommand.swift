import AppKit
import Common

struct LayoutCommand: Command {
    let args: LayoutCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async throws -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        let targetDescription = args.toggleBetween.val.first(where: { !window.matchesDescription($0) })
            ?? args.toggleBetween.val.first.orDie()
        if window.matchesDescription(targetDescription) { return .fail }
        switch targetDescription {
            case .h_accordion:
                let result = changeTilingLayout(io, targetLayout: .accordion, targetOrientation: .h, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .v_accordion:
                let result = changeTilingLayout(io, targetLayout: .accordion, targetOrientation: .v, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .h_tiles:
                let result = changeTilingLayout(io, targetLayout: .tiles, targetOrientation: .h, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .v_tiles:
                let result = changeTilingLayout(io, targetLayout: .tiles, targetOrientation: .v, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .accordion:
                let result = changeTilingLayout(io, targetLayout: .accordion, targetOrientation: nil, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .tiles:
                let result = changeTilingLayout(io, targetLayout: .tiles, targetOrientation: nil, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .stack:
                let result = changeTilingLayout(io, targetLayout: .stack, targetOrientation: nil, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .horizontal:
                let result = changeTilingLayout(io, targetLayout: nil, targetOrientation: .h, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .vertical:
                let result = changeTilingLayout(io, targetLayout: nil, targetOrientation: .v, window: window)
                if result == .succ { recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env) }
                return result
            case .tiling:
                guard let parent = window.parent else { return .fail }
                switch parent.cases {
                    case .macosPopupWindowsContainer:
                        return .fail // Impossible
                    case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
                        return .fail(io.err("Can't change layout for macOS minimized, fullscreen windows or windows or hidden apps. This behavior is subject to change"))
                    case .tilingContainer:
                        return .succ // Nothing to do
                    case .workspace(let workspace):
                        window.lastFloatingSize = try await window.getAxSize() ?? window.lastFloatingSize
                        try await window.relayoutWindow(on: workspace, forceTile: true)
                        recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env)
                        return .succ
                }
            case .floating:
                let workspace = target.workspace
                window.bindAsFloatingWindow(to: workspace)
                if let size = window.lastFloatingSize { window.setAxFrame(nil, size) }
                recordCapturedWindowAction("layout \(targetDescription.rawValue)", for: window, env: env)
                return .succ
        }
    }
}

@MainActor private func changeTilingLayout(_ io: CmdIo, targetLayout: Layout?, targetOrientation: Orientation?, window: Window) -> BinaryExitCode {
    guard let parent = window.parent else { return .fail }
    switch parent.cases {
        case .tilingContainer(let parent):
            let targetOrientation = targetOrientation ?? parent.orientation
            let targetLayout = targetLayout ?? parent.layout
            parent.layout = targetLayout
            parent.changeOrientation(targetOrientation)
            return .succ
        case .workspace, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return .fail(io.err("The window is non-tiling"))
    }
}

extension Window {
    fileprivate func matchesDescription(_ layout: LayoutCmdArgs.LayoutDescription) -> Bool {
        return switch layout {
            case .accordion:   (parent as? TilingContainer)?.layout == .accordion
            case .tiles:       (parent as? TilingContainer)?.layout == .tiles
            case .stack:       (parent as? TilingContainer)?.layout == .stack
            case .horizontal:  (parent as? TilingContainer)?.orientation == .h
            case .vertical:    (parent as? TilingContainer)?.orientation == .v
            case .h_accordion: (parent as? TilingContainer).map { $0.layout == .accordion && $0.orientation == .h } == true
            case .v_accordion: (parent as? TilingContainer).map { $0.layout == .accordion && $0.orientation == .v } == true
            case .h_tiles:     (parent as? TilingContainer).map { $0.layout == .tiles && $0.orientation == .h } == true
            case .v_tiles:     (parent as? TilingContainer).map { $0.layout == .tiles && $0.orientation == .v } == true
            case .tiling:      parent is TilingContainer
            case .floating:    parent is Workspace
        }
    }
}
