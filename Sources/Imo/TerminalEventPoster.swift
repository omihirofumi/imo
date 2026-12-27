import ApplicationServices
import Foundation
import os

public enum TerminalEventPoster {
    public static let deleteEventTag: Int64 = 0x494D_4F01
    public static let sentinelEventTag: Int64 = 0x494D_4F02
    public static let deleteKeyCode: CGKeyCode = 51
    public static let sentinelKeyCode: CGKeyCode = 90

    private static let logger = Logger(subsystem: "io.github.omihirofumi.inputmethod.Imo", category: "terminal")

    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPrompt() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // Reusing one private event source avoids leaking a 16 KB SLSEventSourceCreate page per call.
    @MainActor
    private static let privateEventSource = CGEventSource(stateID: .privateState)

    @MainActor
    @discardableResult
    public static func postDeletesAndSentinel(count: Int) -> Bool {
        guard count > 0 else { return false }
        guard let source = privateEventSource ?? CGEventSource(stateID: .privateState) else {
            logger.error("Failed to create private CGEventSource")
            return false
        }

        // Clearing flags prevents a physically held Control key from turning synthetic deletes into Ctrl+Backspace.
        for _ in 0..<count {
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: deleteKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: deleteKeyCode, keyDown: false)
            else {
                logger.error("Failed to construct synthetic delete CGEvent")
                return false
            }
            keyDown.flags = []
            keyUp.flags = []
            keyDown.setIntegerValueField(.eventSourceUserData, value: deleteEventTag)
            keyUp.setIntegerValueField(.eventSourceUserData, value: deleteEventTag)
            keyDown.post(tap: .cgSessionEventTap)
            keyUp.post(tap: .cgSessionEventTap)
        }

        guard let sentinelDown = CGEvent(keyboardEventSource: source, virtualKey: sentinelKeyCode, keyDown: true),
              let sentinelUp = CGEvent(keyboardEventSource: source, virtualKey: sentinelKeyCode, keyDown: false)
        else {
            logger.error("Failed to construct synthetic sentinel CGEvent")
            return false
        }
        sentinelDown.flags = []
        sentinelUp.flags = []
        sentinelDown.setIntegerValueField(.eventSourceUserData, value: sentinelEventTag)
        sentinelUp.setIntegerValueField(.eventSourceUserData, value: sentinelEventTag)
        sentinelDown.post(tap: .cgSessionEventTap)
        sentinelUp.post(tap: .cgSessionEventTap)
        return true
    }
}
