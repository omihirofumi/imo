import AppKit
import Carbon
import ImoCore
import InputMethodKit
import os

public enum ImoEventMapper {
    public static func map(event: NSEvent) -> ImoEvent {
        // IMKClient_Modern strips CGEventField.eventSourceUserData across XPC, so detect the F20 sentinel by keyCode first.
        if (event.type == .keyDown || event.type == .keyUp) && event.keyCode == TerminalEventPoster.sentinelKeyCode {
            return .syntheticSentinel(keyUp: event.type == .keyUp)
        }

        let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
        if userData == TerminalEventPoster.deleteEventTag {
            return .syntheticDelete(keyUp: event.type == .keyUp)
        }
        if userData == TerminalEventPoster.sentinelEventTag {
            return .syntheticSentinel(keyUp: event.type == .keyUp)
        }

        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .mouseDown
        case .keyDown:
            return mapKeyDown(event)
        default:
            return .otherModifiedKey
        }
    }

    private static func mapKeyDown(_ event: NSEvent) -> ImoEvent {
        let rawFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: ImoModifiers = []
        if rawFlags.contains(.shift) { modifiers.insert(.shift) }
        if rawFlags.contains(.control) { modifiers.insert(.control) }
        if rawFlags.contains(.option) { modifiers.insert(.option) }
        if rawFlags.contains(.command) { modifiers.insert(.command) }

        let keyCode = event.keyCode
        let isCtrlOnly = modifiers == [.control]

        if isCtrlOnly {
            switch keyCode {
            case 38: return .controlJ
            case 4: return .controlH
            case 45: return .controlN
            case 35: return .controlP
            case 46: return .controlM
            case 40: return .controlK
            case 37: return .controlL
            case 41: return .controlSemicolon
            case 39: return .controlQuote
            case 11: return .controlB
            case 3: return .controlF
            case 15: return .controlR
            case 5: return .controlG
            case 33: return .controlBracketLeft
            default: break
            }
            if let baseChar = event.charactersIgnoringModifiers?.lowercased() {
                switch baseChar {
                case "j": return .controlJ
                case "h": return .controlH
                case "n": return .controlN
                case "p": return .controlP
                case "m": return .controlM
                case "k": return .controlK
                case "l": return .controlL
                case ";": return .controlSemicolon
                case "'": return .controlQuote
                case "b": return .controlB
                case "f": return .controlF
                case "r": return .controlR
                case "g": return .controlG
                case "[": return .controlBracketLeft
                default: break
                }
            }
            return .otherModifiedKey
        }

        if modifiers == [.command],
           keyCode == 9 || event.charactersIgnoringModifiers?.lowercased() == "v"
        {
            return .commandV
        }

        switch keyCode {
        case 36, 76: return .returnKey
        case 53: return .escape
        case 51: return .backspace
        case 48: return .tab
        case 49:
            if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
                return .otherModifiedKey
            }
            return .space(shift: modifiers.contains(.shift))
        case 126: return .upArrow
        case 125: return .downArrow
        case 123:
            if modifiers.isEmpty { return .leftArrow }
            if modifiers == [.shift] { return .shiftLeftArrow }
            if modifiers == [.option] { return .optionLeftArrow }
            return .otherModifiedKey
        case 124:
            if modifiers.isEmpty { return .rightArrow }
            if modifiers == [.shift] { return .shiftRightArrow }
            if modifiers == [.option] { return .optionRightArrow }
            return .otherModifiedKey
        case 97: return modifiers.isEmpty ? .f6 : .otherModifiedKey
        case 98: return modifiers.isEmpty ? .f7 : .otherModifiedKey
        case 100: return modifiers.isEmpty ? .f8 : .otherModifiedKey
        case 101: return modifiers.isEmpty ? .f9 : .otherModifiedKey
        case 109: return modifiers.isEmpty ? .f10 : .otherModifiedKey
        case 115, 116, 117, 119, 121: return .navigationOrDelete
        default: break
        }

        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            return .otherModifiedKey
        }

        if let chars = event.characters, chars.count == 1, let ch = chars.first {
            return .character(ch, modifiers: modifiers)
        }

        return .otherModifiedKey
    }
}

@MainActor
public final class ImoRuntimeEnvironment {
    public static let shared = ImoRuntimeEnvironment()

    public let conversionProvider: KanaKanjiConversionProvider
    public let candidatePanel: CandidatePanel
    private var userDictionaryWindowController: UserDictionaryWindowController?
    private var controllers = NSHashTable<ImoInputController>.weakObjects()
    private var mouseMonitor: Any?

    private init() {
        self.conversionProvider = KanaKanjiConversionProvider()
        self.candidatePanel = CandidatePanel()
    }

    public func openUserDictionary() {
        if userDictionaryWindowController == nil {
            userDictionaryWindowController = UserDictionaryWindowController()
        }
        userDictionaryWindowController?.showWindow()
    }

    public func register(controller: ImoInputController) {
        controllers.add(controller)
    }

    public func installGlobalMouseMonitor() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.notifyGlobalMouseDown()
            }
        }
    }

    public func warmUpAsync() {
        DispatchQueue.main.async { [weak self] in
            self?.conversionProvider.warmUp()
        }
    }

    private func notifyGlobalMouseDown() {
        for controller in controllers.allObjects {
            controller.handleGlobalMouseDown()
        }
    }
}

@MainActor
private final class ImoControllerState {
    private static let logger = Logger(subsystem: "io.github.omihirofumi.inputmethod.Imo", category: "controller")
    private static let axQueryQueue = DispatchQueue(label: "io.github.omihirofumi.inputmethod.Imo.ax-query", qos: .userInteractive)
    private static var didPromptAccessibility = false
    private static let notFoundRange = NSRange(location: NSNotFound, length: NSNotFound)

    private var engine: InputSessionEngine!
    private var activeClient: (any IMKTextInput)?
    private var deleteTimeoutWorkItem: DispatchWorkItem?
    private var anchorRefreshWorkItems: [DispatchWorkItem] = []
    private var pendingTerminalQueryID: UInt64 = 0
    private let candidatePanel: CandidatePanel

    init(
        conversionProvider: any ConversionProviding,
        candidatePanel: CandidatePanel,
        userDictionaryStore: UserDictionaryStore = UserDictionaryStore(),
        isAccessibilityTrusted: @escaping () -> Bool,
        isSecureInputActive: @escaping () -> Bool = { IsSecureEventInputEnabled() }
    ) {
        self.candidatePanel = candidatePanel
        self.engine = InputSessionEngine(
            conversionProvider: conversionProvider,
            queryClient: { [weak self] buffer in
                self?.buildClientContext(buffer: buffer) ?? ClientQueryContext(
                    bundleIdentifier: nil,
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: isAccessibilityTrusted,
            registerUserWord: { reading, word in
                let entry = try UserDictionaryEntry(reading: reading, word: word)
                try userDictionaryStore.add(entry)
            },
            readClipboardText: {
                NSPasteboard.general.string(forType: .string)
            },
            isSecureInputActive: isSecureInputActive
        )
    }

    func activate(client: (any IMKTextInput)?) {
        activeClient = client
        client?.overrideKeyboard(withKeyboardNamed: "com.apple.keylayout.ABC")
        let output = engine.handle(.activate)
        applyEffects(output.effects, client: client)
        if engine.state == .passthrough {
            candidatePanel.hide()
        }
    }

    func deactivate(client: (any IMKTextInput)?) {
        let resolvedClient = client ?? activeClient
        cancelPendingTerminalQuery()
        cancelDeleteTimeout()
        cancelAnchorRefreshes()
        let output = engine.handle(.deactivate)
        applyEffects(output.effects, client: resolvedClient)
        activeClient = nil
    }

    func commitComposition(client: (any IMKTextInput)?) {
        let resolvedClient = client ?? activeClient
        cancelPendingTerminalQuery()
        cancelDeleteTimeout()
        cancelAnchorRefreshes()
        let output = engine.handle(.commitComposition)
        applyEffects(output.effects, client: resolvedClient)
    }

    func cancelComposition(client: (any IMKTextInput)?) {
        let resolvedClient = client ?? activeClient
        cancelPendingTerminalQuery()
        cancelDeleteTimeout()
        cancelAnchorRefreshes()
        let output = engine.handle(.cancelComposition)
        applyEffects(output.effects, client: resolvedClient)
    }

    func hidePalettes() {
        cancelAnchorRefreshes()
        candidatePanel.hide()
    }

    func handle(event: NSEvent, client: (any IMKTextInput)?) -> Bool {
        let resolvedClient = client ?? activeClient
        activeClient = resolvedClient
        let mapped = ImoEventMapper.map(event: event)
        let output = engine.handle(mapped)
        applyEffects(output.effects, client: resolvedClient)
        return output.handled
    }

    func handleGlobalMouseDown() {
        let output = engine.handle(.mouseDown)
        applyEffects(output.effects, client: activeClient)
    }

    private func buildClientContext(buffer: RomajiBuffer) -> ClientQueryContext {
        guard let client = activeClient else {
            return ClientQueryContext(
                bundleIdentifier: nil,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: ""
            )
        }

        let bundleID = client.bundleIdentifier()
        if ClientStrategy.isKnownTerminal(bundleIdentifier: bundleID) {
            return ClientQueryContext(
                bundleIdentifier: bundleID,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: "",
                deferTerminalPrecedingTextQuery: true
            )
        }

        let selectedRange = client.selectedRange()
        guard selectedRange.location != NSNotFound else {
            return ClientQueryContext(
                bundleIdentifier: bundleID,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: ""
            )
        }

        let readLength = min(selectedRange.location, buffer.utf16Count + 40)
        var precedingText: String?
        if readLength > 0 {
            let queryRange = NSRange(location: selectedRange.location - readLength, length: readLength)
            var actualRange = NSRange(location: NSNotFound, length: 0)
            precedingText = client.string(from: queryRange, actualRange: &actualRange)
        }

        return ClientQueryContext(
            bundleIdentifier: bundleID,
            selectedRangeLocation: selectedRange.location,
            selectedRangeLength: selectedRange.length,
            precedingText: precedingText,
            leftContext: ""
        )
    }

    private func applyEffects(_ effects: [EngineEffect], client: (any IMKTextInput)?) {
        for effect in effects {
            switch effect {
            case .setMarkedText(let text, let replacementRange):
                Self.logger.info("Applying marked text (nativeReplacement=\(replacementRange != nil))")
                let attributes: [NSAttributedString.Key: Any] =
                    !text.isEmpty && text != InputSessionEngine.terminalPlaceholderMarkedText
                    ? [.underlineStyle: NSUnderlineStyle.single.rawValue]
                    : [:]
                let attributed = NSAttributedString(string: text, attributes: attributes)
                let nsReplacement = replacementRange.map {
                    NSRange(location: $0.location, length: $0.length)
                } ?? Self.notFoundRange
                let cursorRange = NSRange(location: attributed.length, length: 0)
                client?.setMarkedText(attributed, selectionRange: cursorRange, replacementRange: nsReplacement)

            case .setMarkedSegments(let segments, let replacementRange):
                let attributed = NSMutableAttributedString()
                var focusedLocation: Int?
                for (index, segment) in segments.enumerated() where !segment.text.isEmpty {
                    if segment.isFocused && focusedLocation == nil {
                        focusedLocation = attributed.length
                    }
                    let style = segment.isFocused ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.single.rawValue
                    attributed.append(NSAttributedString(
                        string: segment.text,
                        attributes: [
                            .underlineStyle: style,
                            .markedClauseSegment: index,
                        ]
                    ))
                }
                let nsReplacement = replacementRange.map {
                    NSRange(location: $0.location, length: $0.length)
                } ?? Self.notFoundRange
                let cursorRange = NSRange(location: focusedLocation ?? attributed.length, length: 0)
                client?.setMarkedText(attributed, selectionRange: cursorRange, replacementRange: nsReplacement)

            case .insertText(let text):
                client?.insertText(text, replacementRange: Self.notFoundRange)

            case .showCandidates(let displayState):
                guard let client else { continue }
                let lineRect = resolveCandidateAnchorRect(for: client)
                candidatePanel.update(
                    candidates: displayState.candidates,
                    selectedIndex: displayState.selectedIndex,
                    anchorRect: lineRect,
                    clientWindowLevel: client.windowLevel()
                )
                scheduleAnchorRefreshes(for: client)

            case .showRegistration(let registrationState):
                guard let client else { continue }
                let lineRect = resolveCandidateAnchorRect(for: client)
                candidatePanel.updateRegistration(
                    state: registrationState,
                    anchorRect: lineRect,
                    clientWindowLevel: client.windowLevel()
                )
                scheduleAnchorRefreshes(for: client)

            case .hideCandidates:
                cancelAnchorRefreshes()
                candidatePanel.hide()

            case .queryTerminalPrecedingText(let bundleID, let maxUTF16Length):
                pendingTerminalQueryID &+= 1
                let queryID = pendingTerminalQueryID
                scheduleDeleteTimeout()
                let pid = TerminalAccessibilityReader.resolveClientPID(bundleIdentifier: bundleID)
                let fallbackRect = resolveTerminalCursorRect(for: client)
                let primaryHeight = NSScreen.screens.first?.frame.height
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingTerminalQueryID == queryID else {
                        return
                    }
                    guard let pid else {
                        let out = self.engine.handle(.terminalPrecedingTextResolved(nil))
                        self.applyEffects(out.effects, client: self.activeClient)
                        return
                    }
                    Self.axQueryQueue.async { [weak self] in
                        let precedingText = TerminalAccessibilityReader.queryPrecedingText(
                            pid: pid,
                            maxUTF16Length: maxUTF16Length,
                            fallbackCursorRect: fallbackRect,
                            primaryScreenHeight: primaryHeight
                        )
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.pendingTerminalQueryID == queryID else {
                                return
                            }
                            Self.logger.info(
                                "Resolved terminal AX context (matched=\(precedingText != nil, privacy: .public), utf16=\(precedingText?.utf16.count ?? 0, privacy: .public))"
                            )
                            let out = self.engine.handle(.terminalPrecedingTextResolved(precedingText))
                            self.applyEffects(out.effects, client: self.activeClient)
                        }
                    }
                }

            case .postTerminalDeletes(let count, _):
                Self.logger.info("Posting \(count) terminal delete events + F20 sentinel")
                scheduleDeleteTimeout()
                if !TerminalEventPoster.postDeletesAndSentinel(count: count) {
                    cancelDeleteTimeout()
                    let recovered = engine.handle(.terminalDeleteTimeout)
                    applyEffects(recovered.effects, client: client)
                }

            case .requestAccessibilityPermission:
                Self.logger.warning("Accessibility permission is required to send terminal Backspace events")
                if !Self.didPromptAccessibility {
                    Self.didPromptAccessibility = true
                    TerminalEventPoster.requestAccessibilityPrompt()
                }

            case .commitLearning, .stopConversion:
                break

            case .replayQueuedEvent(let queued):
                let replayed = engine.handle(queued)
                applyEffects(replayed.effects, client: client)
            }
        }
        switch engine.state {
        case .resolvingTerminalPrecedingText, .deletingTerminalRomaji:
            return
        default:
            cancelPendingTerminalQuery()
            cancelDeleteTimeout()
        }
    }

    private func cancelPendingTerminalQuery() {
        pendingTerminalQueryID &+= 1
    }

    private func resolveTerminalCursorRect(for client: (any IMKTextInput)?) -> NSRect? {
        guard let client else { return nil }
        var attrRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &attrRect)
        if Self.hasResolvedScreenOrigin(attrRect) {
            return attrRect
        }
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let first0 = client.firstRect(
            forCharacterRange: NSRange(location: 0, length: 0),
            actualRange: &actualRange
        )
        return Self.hasResolvedScreenOrigin(first0) ? first0 : nil
    }

    private func scheduleDeleteTimeout() {
        cancelDeleteTimeout()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Self.logger.warning("Terminal sentinel event timed out; recovering to passthrough")
            let recovered = self.engine.handle(.terminalDeleteTimeout)
            self.applyEffects(recovered.effects, client: self.activeClient)
        }
        deleteTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
    }

    private func cancelDeleteTimeout() {
        deleteTimeoutWorkItem?.cancel()
        deleteTimeoutWorkItem = nil
    }

    private func scheduleAnchorRefreshes(for client: any IMKTextInput) {
        cancelAnchorRefreshes()
        // TUI apps may redraw status bars during the backspace burst and settle the hardware cursor shortly after.
        let delaysMs = [25, 90]
        anchorRefreshWorkItems = delaysMs.map { delayMs in
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.candidatePanel.isVisible else {
                    return
                }
                switch self.engine.state {
                case .composing, .registering:
                    break
                default:
                    return
                }
                let refreshed = self.resolveCandidateAnchorRect(for: client)
                if Self.hasResolvedScreenOrigin(refreshed) {
                    self.candidatePanel.updateAnchor(
                        anchorRect: refreshed,
                        clientWindowLevel: client.windowLevel()
                    )
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
            return item
        }
    }

    private func cancelAnchorRefreshes() {
        for item in anchorRefreshWorkItems {
            item.cancel()
        }
        anchorRefreshWorkItems.removeAll(keepingCapacity: true)
    }

    private static func hasResolvedScreenOrigin(_ rect: NSRect) -> Bool {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite
        else {
            return false
        }
        let standardized = rect.standardized
        guard standardized != .zero, standardized.origin != .zero else {
            return false
        }
        if NSScreen.screens.isEmpty {
            return true
        }
        let probeRect = NSRect(
            x: standardized.minX,
            y: standardized.minY,
            width: max(standardized.width, 1),
            height: max(standardized.height, 1)
        )
        return NSScreen.screens.contains { $0.frame.insetBy(dx: -2, dy: -2).intersects(probeRect) }
    }

    private func resolveCandidateAnchorRect(for client: any IMKTextInput) -> NSRect {
        let marked = client.markedRange()
        let selected = client.selectedRange()
        let location: Int
        if marked.location != NSNotFound && selected.location != NSNotFound && NSLocationInRange(selected.location, marked) {
            location = selected.location
        } else if marked.location != NSNotFound {
            location = marked.location
        } else if selected.location != NSNotFound {
            location = selected.location
        } else {
            location = 0
        }

        var attrRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &attrRect)

        var actualRange = NSRange(location: NSNotFound, length: 0)
        let firstRect0 = client.firstRect(
            forCharacterRange: NSRange(location: location, length: 0),
            actualRange: &actualRange
        )

        let fallbackLength = max(marked.location != NSNotFound ? marked.length : 1, 1)
        actualRange = NSRange(location: NSNotFound, length: 0)
        let firstRect1 = client.firstRect(
            forCharacterRange: NSRange(location: location, length: fallbackLength),
            actualRange: &actualRange
        )

        let candidates = [attrRect, firstRect0, firstRect1]
        let chosen = candidates.first { Self.hasResolvedScreenOrigin($0) && $0.standardized.height > 0 }
            ?? candidates.first { Self.hasResolvedScreenOrigin($0) }
            ?? .zero

        Self.logger.info(
            "Anchor rects attr=\(NSStringFromRect(attrRect), privacy: .public) first0=\(NSStringFromRect(firstRect0), privacy: .public) first1=\(NSStringFromRect(firstRect1), privacy: .public) chosen=\(NSStringFromRect(chosen), privacy: .public)"
        )
        return chosen
    }
}

// @objc name prevents Swift module-name mangling so IMKServer finds InputMethodServerControllerClass.
@objc(ImoInputController)
public final class ImoInputController: IMKInputController {
    private let state: ImoControllerState

    public override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        let controllerState = MainActor.assumeIsolated {
            ImoControllerState(
                conversionProvider: ImoRuntimeEnvironment.shared.conversionProvider,
                candidatePanel: ImoRuntimeEnvironment.shared.candidatePanel,
                isAccessibilityTrusted: { TerminalEventPoster.isAccessibilityTrusted() }
            )
        }
        self.state = controllerState
        super.init(server: server, delegate: delegate, client: inputClient)
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            ImoRuntimeEnvironment.shared.register(controller: controller)
        }
    }

    public override func recognizedEvents(_ sender: Any!) -> Int {
        // Omitting mouse masks lets IMK call commitComposition: synchronously before click selection changes.
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    public override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        let state = self.state
        nonisolated(unsafe) let senderRef = sender
        MainActor.assumeIsolated {
            state.activate(client: senderRef as? any IMKTextInput)
        }
    }

    public override func deactivateServer(_ sender: Any!) {
        let state = self.state
        nonisolated(unsafe) let senderRef = sender
        MainActor.assumeIsolated {
            state.deactivate(client: senderRef as? any IMKTextInput)
        }
        super.deactivateServer(sender)
    }

    public override func commitComposition(_ sender: Any!) {
        // commitComposition: lives only on the unimplemented NSObject(IMKServerInput) informal protocol, so calling super throws NSInvalidArgumentException.
        let state = self.state
        nonisolated(unsafe) let senderRef = sender
        MainActor.assumeIsolated {
            state.commitComposition(client: senderRef as? any IMKTextInput)
        }
    }

    public override func cancelComposition() {
        // Skipping super avoids IMK calling originalString:/insertText: over already-discarded text.
        let state = self.state
        MainActor.assumeIsolated {
            state.cancelComposition(client: nil)
        }
    }

    public override func hidePalettes() {
        let state = self.state
        MainActor.assumeIsolated {
            state.hidePalettes()
        }
        super.hidePalettes()
    }

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        let state = self.state
        nonisolated(unsafe) let eventRef = event
        nonisolated(unsafe) let senderRef = sender
        return MainActor.assumeIsolated {
            state.handle(event: eventRef, client: senderRef as? any IMKTextInput)
        }
    }

    public override func menu() -> NSMenu! {
        let menu = NSMenu(title: "Imo")
        let item = NSMenuItem(
            title: "ユーザ辞書...",
            action: #selector(openUserDictionary(_:)),
            keyEquivalent: ""
        )
        // TextInputMenuAgent dispatches menu actions to the active controller via doCommandBySelector:.
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc public func openUserDictionary(_ sender: Any?) {
        MainActor.assumeIsolated {
            ImoRuntimeEnvironment.shared.openUserDictionary()
        }
    }

    @MainActor
    public func handleGlobalMouseDown() {
        state.handleGlobalMouseDown()
    }
}
