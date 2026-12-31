import Common

@MainActor var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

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
    // Scratchpad-hidden windows are never focused by AeroSpace. A lagging native focus on one must
    // not be recorded as the native focused id; the post-refresh interception handles it instead.
    if let nativeFocused, ScratchpadManager.shared.isHidden(nativeFocused) {
        return
    }

    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        _ = nativeFocused?.focusWindow()
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    }
    (nativeFocused?.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
}
