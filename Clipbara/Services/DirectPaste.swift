import AppKit

/// Optional "paste into the active app": after a clip is copied and the panel
/// closes, Clipbara presses ⌘V for the user. Off by default. Posting a key
/// event needs the user's permission, and without it the clip is only copied,
/// exactly as when the setting is off.
///
/// macOS lists that permission under Accessibility, but posting events is its
/// own TCC service (PostEvent), separate from the Accessibility API that reads
/// other apps' UI, and it works inside the App Sandbox (Apple DTS:
/// developer.apple.com/forums/thread/820594).
@MainActor
enum DirectPaste {
    nonisolated static let enabledDefaultsKey = "pasteIntoActiveApp"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey)
    }

    /// Whether Clipbara may post ⌘V.
    ///
    /// macOS can cache this result until Clipbara restarts. The system still
    /// enforces the current grant when the events are posted.
    static var hasPermission: Bool {
        CGPreflightPostEventAccess()
    }

    /// Whether the next paste should be followed by ⌘V.
    static var isReady: Bool {
        isEnabled && hasPermission
    }

    /// Asks for permission. If macOS doesn't list the app, the user can
    /// add it in System Settings.
    @discardableResult
    static func requestPermission() -> Bool {
        CGRequestPostEventAccess()
    }

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Sends ⌘V to whichever app has keyboard focus. Call only after the
    /// panel is off screen, or the panel itself receives it.
    @discardableResult
    static func sendPasteShortcut() -> Bool {
        guard hasPermission else { return false }

        let keyCode = PasteKeyCode.current()
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keep keys the user is still holding from mixing into the shortcut.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        // Include the left Command device bit; some apps ignore a Command flag
        // that no physical side key accounts for.
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x0000_0008)
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
        return true
    }
}
