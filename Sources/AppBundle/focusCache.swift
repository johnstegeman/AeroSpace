@MainActor private var lastKnownNativeFocusedWindowId: UInt32? = nil

@MainActor
func isNativeFocusedWindow(_ window: Window) -> Bool {
    lastKnownNativeFocusedWindowId == window.windowId
}

// nativeFocused.windowId is the same as lastKnownNativeFocusedWindowId)
// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor
func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }

    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        _ = nativeFocused?.focusWindow()
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    }

    (nativeFocused?.app as? MacApp)?.lastNativeFocusedWindowId = nativeFocused?.windowId
}

@MainActor
func syncFocusCacheWithNativeFocusIfNeeded(commandSource: CommandSource?) async {
    guard commandSource == .hotkey else {
        return
    }

    updateFocusCache(try? await getNativeFocusedWindow())
}
