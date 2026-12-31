import AppKit
import ApplicationServices
import Foundation

enum TerminalAccessibilityReader {
    private static let messagingTimeoutSeconds: Float = 0.04

    @MainActor
    static func resolveClientPID(bundleIdentifier: String?) -> pid_t? {
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            if bundleIdentifier == nil || frontmost.bundleIdentifier == bundleIdentifier {
                return frontmost.processIdentifier
            }
        }
        guard let bundleIdentifier else {
            return nil
        }
        let matching = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        return (matching.first(where: \.isActive) ?? matching.first)?.processIdentifier
    }

    static func queryPrecedingText(
        pid: pid_t,
        maxUTF16Length: Int,
        fallbackCursorRect: NSRect?,
        primaryScreenHeight: CGFloat?
    ) -> String? {
        guard TerminalEventPoster.isAccessibilityTrusted(), maxUTF16Length > 0 else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeoutSeconds)

        var rawFocused: CFTypeRef?
        var focusedStatus = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &rawFocused
        )
        if focusedStatus == .cannotComplete {
            Thread.sleep(forTimeInterval: 0.002)
            rawFocused = nil
            focusedStatus = AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedUIElementAttribute as CFString,
                &rawFocused
            )
        }
        guard focusedStatus == .success,
              let rawFocused,
              CFGetTypeID(rawFocused) == AXUIElementGetTypeID()
        else {
            return nil
        }
        let focusedElement = unsafeDowncast(rawFocused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focusedElement, messagingTimeoutSeconds)

        if let selected = copySelectedTextRange(focusedElement),
           selected.length == 0,
           selected.location > 0
        {
            let readLength = min(selected.location, maxUTF16Length)
            let range = CFRange(location: selected.location - readLength, length: readLength)
            if let text = stringForRange(focusedElement, range: range), !text.isEmpty {
                return text
            }
        }

        guard let cursorRect = fallbackCursorRect,
              isUsableCursorRect(cursorRect),
              cursorRect.minX > 2.0,
              let primaryHeight = primaryScreenHeight
        else {
            return nil
        }

        var probePoint = CGPoint(x: cursorRect.minX - 2.0, y: primaryHeight - cursorRect.midY)
        guard let axPoint = AXValueCreate(.cgPoint, &probePoint) else {
            return nil
        }
        var rawLeftRange: CFTypeRef?
        let posStatus = AXUIElementCopyParameterizedAttributeValue(
            focusedElement,
            kAXRangeForPositionParameterizedAttribute as CFString,
            axPoint,
            &rawLeftRange
        )
        guard posStatus == .success,
              let rawLeftRange,
              CFGetTypeID(rawLeftRange) == AXValueGetTypeID()
        else {
            return nil
        }
        var leftRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(unsafeDowncast(rawLeftRange, to: AXValue.self), .cfRange, &leftRange),
              leftRange.location >= 0
        else {
            return nil
        }

        let endOffset: Int
        if let bounds = boundsForRange(focusedElement, range: leftRange),
           cursorRect.minX <= bounds.origin.x + 1.0
        {
            endOffset = leftRange.location
        } else {
            endOffset = leftRange.location + max(leftRange.length, 1)
        }
        guard endOffset > 0 else {
            return nil
        }

        let readLength = min(endOffset, maxUTF16Length)
        let range = CFRange(location: endOffset - readLength, length: readLength)
        return stringForRange(focusedElement, range: range)
    }

    private static func copySelectedTextRange(_ element: AXUIElement) -> CFRange? {
        var rawRange: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rawRange
        )
        guard status == .success,
              let rawRange,
              CFGetTypeID(rawRange) == AXValueGetTypeID()
        else {
            return nil
        }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(unsafeDowncast(rawRange, to: AXValue.self), .cfRange, &range) else {
            return nil
        }
        return range
    }

    private static func boundsForRange(_ element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        guard let axRange = AXValueCreate(.cfRange, &mutableRange) else {
            return nil
        }
        var rawBounds: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRange,
            &rawBounds
        )
        guard status == .success,
              let rawBounds,
              CFGetTypeID(rawBounds) == AXValueGetTypeID()
        else {
            return nil
        }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(rawBounds, to: AXValue.self), .cgRect, &rect) else {
            return nil
        }
        return rect
    }

    private static func stringForRange(_ element: AXUIElement, range: CFRange) -> String? {
        guard range.location >= 0, range.length > 0 else {
            return nil
        }
        var mutableRange = range
        if let axRange = AXValueCreate(.cfRange, &mutableRange) {
            var rawString: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                axRange,
                &rawString
            )
            if status == .success, let str = rawString as? String {
                return str
            }
        }

        var rawValue: CFTypeRef?
        let valueStatus = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &rawValue
        )
        guard valueStatus == .success, let fullText = rawValue as? String else {
            return nil
        }
        let nsText = fullText as NSString
        guard range.location <= nsText.length else {
            return nil
        }
        let clampedLength = min(range.length, nsText.length - range.location)
        guard clampedLength > 0 else {
            return nil
        }
        return nsText.substring(with: NSRange(location: range.location, length: clampedLength))
    }

    private static func isUsableCursorRect(_ rect: NSRect) -> Bool {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite
        else {
            return false
        }
        return rect.standardized != .zero
    }
}
