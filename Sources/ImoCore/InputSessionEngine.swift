import Foundation

public struct ImoModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let shift = ImoModifiers(rawValue: 1 << 0)
    public static let control = ImoModifiers(rawValue: 1 << 1)
    public static let option = ImoModifiers(rawValue: 1 << 2)
    public static let command = ImoModifiers(rawValue: 1 << 3)
}

public enum ImoEvent: Sendable, Equatable {
    case character(Character, modifiers: ImoModifiers)
    case controlJ
    case controlH
    case controlN
    case controlP
    case controlM
    case controlK
    case controlL
    case controlSemicolon
    case controlQuote
    case controlB
    case controlF
    case controlR
    case controlG
    case controlBracketLeft
    case commandV
    case space(shift: Bool)
    case returnKey
    case escape
    case backspace
    case tab
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow
    case shiftLeftArrow
    case shiftRightArrow
    case optionLeftArrow
    case optionRightArrow
    case f6
    case f7
    case f8
    case f9
    case f10
    case navigationOrDelete
    case otherModifiedKey
    case syntheticDelete(keyUp: Bool)
    case syntheticSentinel(keyUp: Bool)
    case mouseDown
    case activate
    case deactivate
    case commitComposition
    case cancelComposition
    case terminalDeleteTimeout
    case terminalPrecedingTextResolved(String?)
}

public struct CandidateDisplayState: Sendable, Equatable {
    public let candidates: [String]
    public let selectedIndex: Int
    public let originalRomaji: String

    public init(candidates: [String], selectedIndex: Int, originalRomaji: String) {
        self.candidates = candidates
        self.selectedIndex = selectedIndex
        self.originalRomaji = originalRomaji
    }
}

public struct RegistrationDisplayState: Sendable, Equatable {
    public let targetReading: String
    public let committedWord: String
    public let subConversion: CandidateDisplayState?
    public let errorMessage: String?

    public init(
        targetReading: String,
        committedWord: String,
        subConversion: CandidateDisplayState?,
        errorMessage: String?
    ) {
        self.targetReading = targetReading
        self.committedWord = committedWord
        self.subConversion = subConversion
        self.errorMessage = errorMessage
    }
}

public struct MarkedTextSegment: Sendable, Equatable {
    public let text: String
    public let isFocused: Bool

    public init(text: String, isFocused: Bool) {
        self.text = text
        self.isFocused = isFocused
    }
}

public enum EngineEffect: Sendable, Equatable {
    case setMarkedText(text: String, replacementRange: TextReplacementRange?)
    case setMarkedSegments([MarkedTextSegment], replacementRange: TextReplacementRange?)
    case insertText(String)
    case showCandidates(CandidateDisplayState)
    case showRegistration(RegistrationDisplayState)
    case hideCandidates
    case queryTerminalPrecedingText(bundleIdentifier: String?, maxUTF16Length: Int)
    case postTerminalDeletes(count: Int, romaji: String)
    case requestAccessibilityPermission
    case commitLearning(selectedIndex: Int)
    case stopConversion
    case replayQueuedEvent(ImoEvent)
}

public struct EngineOutput: Sendable, Equatable {
    public let handled: Bool
    public let effects: [EngineEffect]

    public init(handled: Bool, effects: [EngineEffect] = []) {
        self.handled = handled
        self.effects = effects
    }
}

public struct ClientQueryContext: Sendable, Equatable {
    public let bundleIdentifier: String?
    public let selectedRangeLocation: Int?
    public let selectedRangeLength: Int
    public let precedingText: String?
    public let leftContext: String
    public let deferTerminalPrecedingTextQuery: Bool

    public init(
        bundleIdentifier: String?,
        selectedRangeLocation: Int?,
        selectedRangeLength: Int,
        precedingText: String?,
        leftContext: String,
        deferTerminalPrecedingTextQuery: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.selectedRangeLocation = selectedRangeLocation
        self.selectedRangeLength = selectedRangeLength
        self.precedingText = precedingText
        self.leftContext = leftContext
        self.deferTerminalPrecedingTextQuery = deferTerminalPrecedingTextQuery
    }
}

public final class InputSessionEngine {
    public static let terminalPlaceholderMarkedText = "\u{200B}"
    public static let candidatePageSize = 9

    public struct LockedClause: Sendable, Equatable {
        public let kana: String
        public let romaji: String
        public let committedText: String

        public init(kana: String, romaji: String, committedText: String) {
            self.kana = kana
            self.romaji = romaji
            self.committedText = committedText
        }
    }

    public struct ComposingSession: Sendable, Equatable {
        public let originalRomaji: String
        public let baseLeftContext: String
        public var literalPrefixCount: Int
        public var lockedClauses: [LockedClause]
        public var activeKana: String
        public var activeRomaji: String
        public var remainingKana: String
        public var remainingRomaji: String
        public var remainingPreviewText: String
        public var candidates: [String]
        public var selectedIndex: Int
        public var isRangeAdjusted: Bool
        public let replacementRange: TextReplacementRange?

        public init(
            originalRomaji: String,
            readingHiragana: String,
            candidates: [String],
            selectedIndex: Int,
            replacementRange: TextReplacementRange?,
            baseLeftContext: String = "",
            literalPrefixCount: Int = 0,
            lockedClauses: [LockedClause] = [],
            activeRomaji: String? = nil,
            remainingKana: String = "",
            remainingRomaji: String = "",
            remainingPreviewText: String = "",
            isRangeAdjusted: Bool = false
        ) {
            self.originalRomaji = originalRomaji
            self.baseLeftContext = baseLeftContext
            self.literalPrefixCount = literalPrefixCount
            self.lockedClauses = lockedClauses
            self.activeKana = readingHiragana
            self.activeRomaji = activeRomaji ?? originalRomaji
            self.remainingKana = remainingKana
            self.remainingRomaji = remainingRomaji
            self.remainingPreviewText = remainingPreviewText
            self.candidates = candidates
            self.selectedIndex = selectedIndex
            self.isRangeAdjusted = isRangeAdjusted
            self.replacementRange = replacementRange
        }

        public var readingHiragana: String {
            activeKana
        }

        public var literalPrefix: String {
            String(originalRomaji.prefix(literalPrefixCount))
        }

        public var convertingRomaji: String {
            String(originalRomaji.dropFirst(literalPrefixCount))
        }

        public var lockedClausesText: String {
            lockedClauses.map(\.committedText).joined()
        }

        public var activeSelectedCandidate: String {
            guard !candidates.isEmpty else { return activeRomaji }
            let clamped = max(0, min(selectedIndex, candidates.count - 1))
            return candidates[clamped]
        }

        public var selectedCandidate: String {
            literalPrefix + lockedClausesText + activeSelectedCandidate + remainingPreviewText
        }

        public var hasMultipleSegments: Bool {
            isRangeAdjusted || literalPrefixCount > 0 || !lockedClauses.isEmpty || !remainingKana.isEmpty
        }

        public var markedSegments: [MarkedTextSegment] {
            var segments: [MarkedTextSegment] = []
            if !literalPrefix.isEmpty {
                segments.append(MarkedTextSegment(text: literalPrefix, isFocused: false))
            }
            for clause in lockedClauses where !clause.committedText.isEmpty {
                segments.append(MarkedTextSegment(text: clause.committedText, isFocused: false))
            }
            if !activeSelectedCandidate.isEmpty {
                segments.append(MarkedTextSegment(text: activeSelectedCandidate, isFocused: true))
            }
            if !remainingPreviewText.isEmpty {
                segments.append(MarkedTextSegment(text: remainingPreviewText, isFocused: false))
            }
            return segments
        }

        public var displayState: CandidateDisplayState {
            CandidateDisplayState(
                candidates: candidates,
                selectedIndex: selectedIndex,
                originalRomaji: activeRomaji
            )
        }
    }

    public struct SubConversion: Sendable, Equatable {
        public let originalRomaji: String
        public let candidates: [String]
        public var selectedIndex: Int

        public var selectedCandidate: String {
            guard !candidates.isEmpty else { return originalRomaji }
            let clamped = max(0, min(selectedIndex, candidates.count - 1))
            return candidates[clamped]
        }

        public var displayState: CandidateDisplayState {
            CandidateDisplayState(
                candidates: candidates,
                selectedIndex: selectedIndex,
                originalRomaji: originalRomaji
            )
        }
    }

    public struct RegistrationSession: Sendable, Equatable {
        public let parentSession: ComposingSession
        public let targetReading: String
        public var wordText: String
        public var subConversion: SubConversion?
        public var errorMessage: String?

        public var previewWord: String {
            wordText + (subConversion?.selectedCandidate ?? "")
        }

        public var markedText: String {
            "▼\(targetReading)【\(previewWord)】"
        }

        public var displayState: RegistrationDisplayState {
            RegistrationDisplayState(
                targetReading: targetReading,
                committedWord: wordText,
                subConversion: subConversion?.displayState,
                errorMessage: errorMessage
            )
        }
    }

    public enum State: Sendable, Equatable {
        case passthrough
        case resolvingTerminalPrecedingText(
            bundleIdentifier: String?,
            snapshotBuffer: RomajiBuffer,
            pendingEvents: [ImoEvent]
        )
        case deletingTerminalRomaji(
            clearingPlaceholder: Bool,
            remainingDeletes: Int,
            session: ComposingSession,
            pendingEvents: [ImoEvent]
        )
        case composing(ComposingSession)
        case registering(RegistrationSession)
    }

    public private(set) var buffer = RomajiBuffer()
    public private(set) var state: State = .passthrough
    public private(set) var lastCommittedContext: String = ""

    private let conversionProvider: any ConversionProviding
    private let queryClient: (RomajiBuffer) -> ClientQueryContext
    private let isAccessibilityTrusted: () -> Bool
    private let registerUserWord: (String, String) throws -> Void
    private let readClipboardText: () -> String?
    private let isSecureInputActive: () -> Bool

    public init(
        conversionProvider: any ConversionProviding,
        queryClient: @escaping (RomajiBuffer) -> ClientQueryContext,
        isAccessibilityTrusted: @escaping () -> Bool,
        registerUserWord: @escaping (String, String) throws -> Void = { _, _ in },
        readClipboardText: @escaping () -> String? = { nil },
        isSecureInputActive: @escaping () -> Bool = { false }
    ) {
        self.conversionProvider = conversionProvider
        self.queryClient = queryClient
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.registerUserWord = registerUserWord
        self.readClipboardText = readClipboardText
        self.isSecureInputActive = isSecureInputActive
    }

    public func handle(_ event: ImoEvent) -> EngineOutput {
        if !Self.bypassesSecureInputGuard(event), isSecureInputActive() {
            return handleSecureInput()
        }
        switch state {
        case .passthrough:
            return handlePassthrough(event)
        case .resolvingTerminalPrecedingText(let bundleIdentifier, let snapshotBuffer, let pendingEvents):
            return handleResolvingTerminalPrecedingText(
                event,
                bundleIdentifier: bundleIdentifier,
                snapshotBuffer: snapshotBuffer,
                pendingEvents: pendingEvents
            )
        case .deletingTerminalRomaji(let clearingPlaceholder, let remainingDeletes, let session, let pendingEvents):
            return handleDeletingTerminalRomaji(
                event,
                clearingPlaceholder: clearingPlaceholder,
                remainingDeletes: remainingDeletes,
                session: session,
                pendingEvents: pendingEvents
            )
        case .composing(let session):
            return handleComposing(event, session: session)
        case .registering(let session):
            return handleRegistering(event, session: session)
        }
    }

    private func handlePassthrough(_ event: ImoEvent) -> EngineOutput {
        switch event {
        case .character(let character, let modifiers):
            if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
                buffer.reset()
            } else {
                buffer.record(character: character)
            }
            return EngineOutput(handled: false)

        case .controlJ:
            return startConversion()

        case .controlH, .backspace:
            buffer.deleteLast()
            return EngineOutput(handled: false)

        case .space, .returnKey, .escape, .tab,
             .upArrow, .downArrow, .leftArrow, .rightArrow,
             .shiftLeftArrow, .shiftRightArrow, .optionLeftArrow, .optionRightArrow,
             .f6, .f7, .f8, .f9, .f10,
             .navigationOrDelete, .otherModifiedKey,
             .controlN, .controlP, .controlM, .controlK, .controlL,
             .controlSemicolon, .controlQuote, .controlB, .controlF,
             .controlR, .controlG, .controlBracketLeft:
            buffer.reset()
            return EngineOutput(handled: false)

        case .commandV, .mouseDown:
            buffer.reset()
            lastCommittedContext = ""
            return EngineOutput(handled: false)

        case .activate, .deactivate, .commitComposition, .cancelComposition:
            buffer.reset()
            lastCommittedContext = ""
            return EngineOutput(handled: false)

        case .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout, .terminalPrecedingTextResolved:
            return EngineOutput(handled: false)
        }
    }

    private func startConversion() -> EngineOutput {
        guard !buffer.isEmpty else {
            return EngineOutput(handled: false)
        }

        let context = queryClient(buffer)
        if context.deferTerminalPrecedingTextQuery,
           ClientStrategy.isKnownTerminal(bundleIdentifier: context.bundleIdentifier) || context.selectedRangeLocation == nil
        {
            guard isAccessibilityTrusted() else {
                buffer.reset()
                return EngineOutput(
                    handled: true,
                    effects: [
                        .setMarkedText(text: "", replacementRange: nil),
                        .requestAccessibilityPermission,
                    ]
                )
            }
            let snapshot = buffer
            buffer.reset()
            state = .resolvingTerminalPrecedingText(
                bundleIdentifier: context.bundleIdentifier,
                snapshotBuffer: snapshot,
                pendingEvents: []
            )
            // Return immediately with a placeholder preedit so the client exits its synchronous IMKInputSession wait before AX Mach IPC runs.
            return EngineOutput(
                handled: true,
                effects: [
                    .setMarkedText(text: Self.terminalPlaceholderMarkedText, replacementRange: nil),
                    .queryTerminalPrecedingText(
                        bundleIdentifier: context.bundleIdentifier,
                        maxUTF16Length: max(snapshot.utf16Count + 16, 64)
                    ),
                ]
            )
        }

        let strategy = ClientStrategy.decide(
            bundleIdentifier: context.bundleIdentifier,
            selectedRangeLocation: context.selectedRangeLocation,
            selectedRangeLength: context.selectedRangeLength,
            precedingText: context.precedingText,
            buffer: buffer
        )

        switch strategy {
        case .abortStaleBuffer:
            buffer.reset()
            return EngineOutput(handled: true)

        case .nativeReplacement(let range, let matchedRomaji):
            let leftContext = effectiveLeftContext(from: context, replacingCount: matchedRomaji.count)
            let result = conversionProvider.convert(romaji: matchedRomaji, leftContext: leftContext)
            let candidates = result.candidates.isEmpty ? [matchedRomaji] : result.candidates
            let reading = result.hiragana.isEmpty ? matchedRomaji : result.hiragana
            let session = ComposingSession(
                originalRomaji: matchedRomaji,
                readingHiragana: reading,
                candidates: candidates,
                selectedIndex: 0,
                replacementRange: range,
                baseLeftContext: leftContext
            )
            buffer.reset()
            state = .composing(session)
            return EngineOutput(
                handled: true,
                effects: [
                    .setMarkedText(text: session.selectedCandidate, replacementRange: range),
                    .showCandidates(session.displayState),
                ]
            )

        case .terminalBackspace(let deleteCount, let romaji):
            guard isAccessibilityTrusted() else {
                buffer.reset()
                return EngineOutput(
                    handled: true,
                    effects: [
                        .setMarkedText(text: "", replacementRange: nil),
                        .requestAccessibilityPermission,
                    ]
                )
            }
            let leftContext = String(lastCommittedContext.suffix(40))
            let result = conversionProvider.convert(romaji: romaji, leftContext: leftContext)
            let candidates = result.candidates.isEmpty ? [romaji] : result.candidates
            let reading = result.hiragana.isEmpty ? romaji : result.hiragana
            let session = ComposingSession(
                originalRomaji: romaji,
                readingHiragana: reading,
                candidates: candidates,
                selectedIndex: 0,
                replacementRange: nil,
                baseLeftContext: leftContext
            )
            buffer.reset()
            state = .deletingTerminalRomaji(
                clearingPlaceholder: true,
                remainingDeletes: deleteCount,
                session: session,
                pendingEvents: []
            )
            // Immediate non-empty preedit puts Ghostty and Rex into composing mode on Ctrl+J so 0x0A is not sent to the PTY.
            return EngineOutput(
                handled: true,
                effects: [
                    .setMarkedText(text: Self.terminalPlaceholderMarkedText, replacementRange: nil),
                    .postTerminalDeletes(count: deleteCount + 1, romaji: romaji),
                ]
            )
        }
    }

    private func handleResolvingTerminalPrecedingText(
        _ event: ImoEvent,
        bundleIdentifier: String?,
        snapshotBuffer: RomajiBuffer,
        pendingEvents: [ImoEvent]
    ) -> EngineOutput {
        switch event {
        case .terminalPrecedingTextResolved(let rawPrecedingText):
            let sanitized = rawPrecedingText.map { text -> String in
                if text.hasSuffix(Self.terminalPlaceholderMarkedText) {
                    return String(text.dropLast(Self.terminalPlaceholderMarkedText.count))
                }
                return text
            }
            let strategy = ClientStrategy.decide(
                bundleIdentifier: bundleIdentifier,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: sanitized,
                buffer: snapshotBuffer
            )
            let deleteCount: Int
            let romaji: String
            switch strategy {
            case .terminalBackspace(let count, let matchedRomaji):
                deleteCount = count
                romaji = matchedRomaji
            case .nativeReplacement, .abortStaleBuffer:
                deleteCount = snapshotBuffer.scalarCount
                romaji = snapshotBuffer.text
            }
            let leftContext = String(lastCommittedContext.suffix(40))
            let result = conversionProvider.convert(romaji: romaji, leftContext: leftContext)
            let candidates = result.candidates.isEmpty ? [romaji] : result.candidates
            let reading = result.hiragana.isEmpty ? romaji : result.hiragana
            let session = ComposingSession(
                originalRomaji: romaji,
                readingHiragana: reading,
                candidates: candidates,
                selectedIndex: 0,
                replacementRange: nil,
                baseLeftContext: leftContext
            )
            state = .deletingTerminalRomaji(
                clearingPlaceholder: true,
                remainingDeletes: deleteCount,
                session: session,
                pendingEvents: pendingEvents
            )
            return EngineOutput(
                handled: true,
                effects: [
                    .postTerminalDeletes(count: deleteCount + 1, romaji: romaji),
                ]
            )

        case .terminalDeleteTimeout, .deactivate, .commitComposition, .cancelComposition:
            state = .passthrough
            buffer.reset()
            lastCommittedContext = ""
            conversionProvider.stopComposition()
            return EngineOutput(
                handled: false,
                effects: [
                    .setMarkedText(text: "", replacementRange: nil),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .activate, .mouseDown, .syntheticDelete, .syntheticSentinel:
            return EngineOutput(handled: false)

        default:
            var updatedQueue = pendingEvents
            updatedQueue.append(event)
            state = .resolvingTerminalPrecedingText(
                bundleIdentifier: bundleIdentifier,
                snapshotBuffer: snapshotBuffer,
                pendingEvents: updatedQueue
            )
            return EngineOutput(handled: true)
        }
    }

    private func handleDeletingTerminalRomaji(
        _ event: ImoEvent,
        clearingPlaceholder: Bool,
        remainingDeletes: Int,
        session: ComposingSession,
        pendingEvents: [ImoEvent]
    ) -> EngineOutput {
        switch event {
        case .syntheticDelete(let keyUp):
            if keyUp {
                return EngineOutput(handled: false)
            }
            if clearingPlaceholder {
                state = .deletingTerminalRomaji(
                    clearingPlaceholder: false,
                    remainingDeletes: remainingDeletes,
                    session: session,
                    pendingEvents: pendingEvents
                )
                return EngineOutput(
                    handled: true,
                    effects: [.setMarkedText(text: "", replacementRange: nil)]
                )
            }
            let nextRemaining = max(0, remainingDeletes - 1)
            state = .deletingTerminalRomaji(
                clearingPlaceholder: false,
                remainingDeletes: nextRemaining,
                session: session,
                pendingEvents: pendingEvents
            )
            return EngineOutput(handled: false)

        case .backspace where clearingPlaceholder:
            state = .deletingTerminalRomaji(
                clearingPlaceholder: false,
                remainingDeletes: remainingDeletes,
                session: session,
                pendingEvents: pendingEvents
            )
            return EngineOutput(
                handled: true,
                effects: [.setMarkedText(text: "", replacementRange: nil)]
            )

        // IMKClient_Modern strips CGEventField.eventSourceUserData across XPC, so synthetic deletes arrive as plain .backspace.
        case .backspace where remainingDeletes > 0:
            state = .deletingTerminalRomaji(
                clearingPlaceholder: false,
                remainingDeletes: remainingDeletes - 1,
                session: session,
                pendingEvents: pendingEvents
            )
            return EngineOutput(handled: false)

        case .syntheticSentinel(let keyUp):
            if keyUp {
                return EngineOutput(handled: true)
            }
            state = .composing(session)
            var effects: [EngineEffect] = [
                .setMarkedText(text: session.selectedCandidate, replacementRange: nil),
                .showCandidates(session.displayState),
            ]
            for queued in pendingEvents {
                effects.append(.replayQueuedEvent(queued))
            }
            return EngineOutput(handled: true, effects: effects)

        case .terminalDeleteTimeout:
            if !clearingPlaceholder && remainingDeletes == 0 {
                state = .composing(session)
                var effects: [EngineEffect] = [
                    .setMarkedText(text: session.selectedCandidate, replacementRange: nil),
                    .showCandidates(session.displayState),
                ]
                for queued in pendingEvents {
                    effects.append(.replayQueuedEvent(queued))
                }
                return EngineOutput(handled: false, effects: effects)
            }
            state = .passthrough
            buffer.reset()
            lastCommittedContext = ""
            conversionProvider.stopComposition()
            var effects: [EngineEffect] = [.stopConversion, .hideCandidates]
            if clearingPlaceholder {
                effects.insert(.setMarkedText(text: "", replacementRange: nil), at: 0)
            }
            return EngineOutput(handled: false, effects: effects)

        case .deactivate, .commitComposition, .cancelComposition:
            state = .passthrough
            buffer.reset()
            lastCommittedContext = ""
            conversionProvider.stopComposition()
            var effects: [EngineEffect] = [.stopConversion, .hideCandidates]
            if clearingPlaceholder {
                effects.insert(.setMarkedText(text: "", replacementRange: nil), at: 0)
            }
            return EngineOutput(handled: false, effects: effects)

        case .activate, .mouseDown, .terminalPrecedingTextResolved:
            return EngineOutput(handled: false)

        default:
            var updatedQueue = pendingEvents
            updatedQueue.append(event)
            state = .deletingTerminalRomaji(
                clearingPlaceholder: clearingPlaceholder,
                remainingDeletes: remainingDeletes,
                session: session,
                pendingEvents: updatedQueue
            )
            return EngineOutput(handled: true)
        }
    }

    private func handleComposing(_ event: ImoEvent, session: ComposingSession) -> EngineOutput {
        var mutableSession = session
        switch event {
        case .space(let shift):
            if !shift && !session.candidates.isEmpty && session.selectedIndex >= session.candidates.count - 1 {
                return enterRegistration(from: session)
            }
            return shift
                ? moveSelection(session: &mutableSession, delta: -1)
                : moveSelection(session: &mutableSession, delta: 1)

        case .controlN, .downArrow:
            if !session.candidates.isEmpty && session.selectedIndex >= session.candidates.count - 1 {
                return enterRegistration(from: session)
            }
            return moveSelection(session: &mutableSession, delta: 1)

        case .controlP, .upArrow:
            return moveSelection(session: &mutableSession, delta: -1)

        case .controlR:
            return enterRegistration(from: session)

        case .returnKey, .controlM:
            return commitEntireSession(session)

        case .controlJ, .f6:
            let hiragana = session.activeKana
            if session.activeSelectedCandidate == hiragana {
                return commitEntireSession(session)
            }
            selectOrInsertCandidate(hiragana, session: &mutableSession)
            return renderComposing(mutableSession)

        case .controlK, .f7:
            let katakana = KanaKanjiConversionProvider.hiraganaToKatakana(session.activeKana)
            selectOrInsertCandidate(katakana, session: &mutableSession)
            return renderComposing(mutableSession)

        case .f8:
            let halfKana = KanaKanjiConversionProvider.toHalfWidthKatakana(session.activeKana)
            selectOrInsertCandidate(halfKana, session: &mutableSession)
            return renderComposing(mutableSession)

        case .controlL, .f9:
            let lower = KanaKanjiConversionProvider.toFullWidthRoman(session.activeRomaji.lowercased())
            let upper = KanaKanjiConversionProvider.toFullWidthRoman(session.activeRomaji.uppercased())
            let cap = KanaKanjiConversionProvider.toFullWidthRoman(KanaKanjiConversionProvider.capitalizedASCII(session.activeRomaji))
            let next = nextCycledForm(current: session.activeSelectedCandidate, forms: [lower, upper, cap])
            selectOrInsertCandidate(next, session: &mutableSession)
            return renderComposing(mutableSession)

        case .controlSemicolon, .controlQuote, .f10:
            let lower = session.activeRomaji.lowercased()
            let upper = session.activeRomaji.uppercased()
            let cap = KanaKanjiConversionProvider.capitalizedASCII(session.activeRomaji)
            let next = nextCycledForm(current: session.activeSelectedCandidate, forms: [lower, upper, cap])
            selectOrInsertCandidate(next, session: &mutableSession)
            return renderComposing(mutableSession)

        case .shiftLeftArrow, .controlB:
            return resizeActiveSpan(session: &mutableSession, delta: -1)

        case .shiftRightArrow, .controlF:
            return resizeActiveSpan(session: &mutableSession, delta: 1)

        case .optionRightArrow:
            guard session.literalPrefixCount + 1 < session.originalRomaji.count else {
                return EngineOutput(handled: true)
            }
            return shiftLiteralPrefix(session: &mutableSession, delta: 1)

        case .optionLeftArrow:
            guard session.literalPrefixCount > 0 else {
                return EngineOutput(handled: true)
            }
            return shiftLiteralPrefix(session: &mutableSession, delta: -1)

        case .rightArrow:
            guard session.isRangeAdjusted else {
                return commitAndPassthrough(session)
            }
            guard !session.remainingKana.isEmpty else {
                return EngineOutput(handled: true)
            }
            return lockActiveAndAdvance(session: &mutableSession, chosenText: session.activeSelectedCandidate, learningIndex: session.selectedIndex)

        case .leftArrow:
            guard session.isRangeAdjusted else {
                return commitAndPassthrough(session)
            }
            guard !session.lockedClauses.isEmpty else {
                return EngineOutput(handled: true)
            }
            return stepBackToPreviousClause(session: &mutableSession)

        case .tab:
            if session.isRangeAdjusted && !session.remainingKana.isEmpty {
                return lockActiveAndAdvance(session: &mutableSession, chosenText: session.activeSelectedCandidate, learningIndex: session.selectedIndex)
            }
            return commitAndPassthrough(session)

        case .escape, .controlBracketLeft, .controlG:
            let original = session.originalRomaji
            conversionProvider.stopComposition()
            buffer.reset()
            buffer.recordString(original)
            state = .passthrough
            return EngineOutput(
                handled: true,
                effects: [
                    .insertText(original),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .backspace:
            conversionProvider.stopComposition()
            buffer.reset()
            state = .passthrough
            return EngineOutput(
                handled: true,
                effects: [
                    .setMarkedText(text: "", replacementRange: nil),
                    .insertText(""),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .character(let character, let modifiers):
            let hasShortcutModifier = modifiers.contains(.command)
                || modifiers.contains(.control)
                || modifiers.contains(.option)
            if !hasShortcutModifier,
               let scalar = character.unicodeScalars.first,
               character.unicodeScalars.count == 1,
               (0x31...0x39).contains(scalar.value)
            {
                let slotOffset = Int(scalar.value - 0x31)
                let clampedSelected = max(0, min(session.selectedIndex, max(0, session.candidates.count - 1)))
                let pageStart = (clampedSelected / Self.candidatePageSize) * Self.candidatePageSize
                let targetIndex = pageStart + slotOffset
                guard targetIndex < session.candidates.count else {
                    return EngineOutput(handled: true)
                }
                let chosen = session.candidates[targetIndex]
                if !session.remainingKana.isEmpty {
                    return lockActiveAndAdvance(session: &mutableSession, chosenText: chosen, learningIndex: targetIndex)
                }
                let committed = session.literalPrefix + session.lockedClausesText + chosen
                conversionProvider.commit(selectedIndex: targetIndex)
                conversionProvider.stopComposition()
                updateCommittedContext(committed)
                buffer.reset()
                state = .passthrough
                return EngineOutput(
                    handled: true,
                    effects: [
                        .insertText(committed),
                        .commitLearning(selectedIndex: targetIndex),
                        .stopConversion,
                        .hideCandidates,
                    ]
                )
            }
            if !hasShortcutModifier,
               let scalar = character.unicodeScalars.first,
               character.unicodeScalars.count == 1,
               (0x21...0x7E).contains(scalar.value)
            {
                let committed = session.selectedCandidate
                let index = session.selectedIndex
                conversionProvider.commit(selectedIndex: index)
                conversionProvider.stopComposition()
                buffer.reset()
                let recordedNext = buffer.record(character: character)
                if recordedNext {
                    updateCommittedContext(committed)
                } else {
                    lastCommittedContext = ""
                }
                state = .passthrough
                // Returning true after inserting both strings avoids libghostty dropping the next key via keyTextAccumulator.
                return EngineOutput(
                    handled: true,
                    effects: [
                        .insertText(committed),
                        .insertText(String(character)),
                        .commitLearning(selectedIndex: index),
                        .stopConversion,
                        .hideCandidates,
                    ]
                )
            }

            let committed = session.selectedCandidate
            let index = session.selectedIndex
            conversionProvider.commit(selectedIndex: index)
            conversionProvider.stopComposition()
            buffer.reset()
            lastCommittedContext = ""
            state = .passthrough
            return EngineOutput(
                handled: false,
                effects: [
                    .insertText(committed),
                    .commitLearning(selectedIndex: index),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .deactivate, .commitComposition, .mouseDown:
            let committed = session.selectedCandidate
            let index = session.selectedIndex
            conversionProvider.commit(selectedIndex: index)
            conversionProvider.stopComposition()
            buffer.reset()
            lastCommittedContext = ""
            state = .passthrough
            return EngineOutput(
                handled: false,
                effects: [
                    .insertText(committed),
                    .commitLearning(selectedIndex: index),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .cancelComposition:
            conversionProvider.stopComposition()
            buffer.reset()
            lastCommittedContext = ""
            state = .passthrough
            return EngineOutput(handled: false, effects: [.stopConversion, .hideCandidates])

        case .navigationOrDelete, .otherModifiedKey, .controlH, .commandV:
            return commitAndPassthrough(session)

        case .activate, .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout, .terminalPrecedingTextResolved:
            return EngineOutput(handled: false)
        }
    }

    private func commitEntireSession(_ session: ComposingSession) -> EngineOutput {
        let committed = session.selectedCandidate
        let index = session.selectedIndex
        conversionProvider.commit(selectedIndex: index)
        conversionProvider.stopComposition()
        updateCommittedContext(committed)
        buffer.reset()
        state = .passthrough
        return EngineOutput(
            handled: true,
            effects: [
                .insertText(committed),
                .commitLearning(selectedIndex: index),
                .stopConversion,
                .hideCandidates,
            ]
        )
    }

    private func commitAndPassthrough(_ session: ComposingSession) -> EngineOutput {
        let committed = session.selectedCandidate
        let index = session.selectedIndex
        conversionProvider.commit(selectedIndex: index)
        conversionProvider.stopComposition()
        buffer.reset()
        lastCommittedContext = ""
        state = .passthrough
        return EngineOutput(
            handled: false,
            effects: [
                .insertText(committed),
                .commitLearning(selectedIndex: index),
                .stopConversion,
                .hideCandidates,
            ]
        )
    }

    private func selectOrInsertCandidate(_ target: String, session: inout ComposingSession) {
        if let existing = session.candidates.firstIndex(of: target) {
            session.selectedIndex = existing
        } else {
            session.candidates.append(target)
            session.selectedIndex = session.candidates.count - 1
        }
    }

    private func nextCycledForm(current: String, forms: [String]) -> String {
        var uniqueForms: [String] = []
        for form in forms where !uniqueForms.contains(form) {
            uniqueForms.append(form)
        }
        guard !uniqueForms.isEmpty else { return current }
        if let idx = uniqueForms.firstIndex(of: current) {
            return uniqueForms[(idx + 1) % uniqueForms.count]
        }
        return uniqueForms[0]
    }

    private func resizeActiveSpan(session: inout ComposingSession, delta: Int) -> EngineOutput {
        session.isRangeAdjusted = true
        let combinedKana = session.activeKana + session.remainingKana
        guard !combinedKana.isEmpty else {
            return renderComposing(session)
        }
        let targetLength = max(1, min(combinedKana.count, session.activeKana.count + delta))
        if targetLength == session.activeKana.count {
            return renderComposing(session)
        }

        let newActiveKana = String(combinedKana.prefix(targetLength))
        let newRemainingKana = String(combinedKana.dropFirst(targetLength))
        let lengths = session.lockedClauses.map(\.kana.count) + [newActiveKana.count, newRemainingKana.count]
        let slices = KanaKanjiConversionProvider.romajiSubstringsForKanaRanges(
            romaji: session.convertingRomaji,
            kanaLengths: lengths
        )
        let activeRomaji = slices.count >= 2 ? slices[slices.count - 2] : newActiveKana
        let remainingRomaji = slices.count >= 1 ? slices[slices.count - 1] : newRemainingKana

        session.activeKana = newActiveKana
        session.activeRomaji = activeRomaji
        session.remainingKana = newRemainingKana
        session.remainingRomaji = remainingRomaji

        let leftContext = String((session.baseLeftContext + session.literalPrefix + session.lockedClausesText).suffix(40))
        if newRemainingKana.isEmpty {
            session.remainingPreviewText = ""
        } else {
            let previewResult = conversionProvider.convertKana(
                newRemainingKana,
                rawRomaji: remainingRomaji,
                leftContext: leftContext
            )
            session.remainingPreviewText = previewResult.candidates.first ?? newRemainingKana
        }

        let activeResult = conversionProvider.convertKana(
            newActiveKana,
            rawRomaji: activeRomaji,
            leftContext: leftContext
        )
        session.candidates = activeResult.candidates.isEmpty ? [activeRomaji] : activeResult.candidates
        session.selectedIndex = 0
        return renderComposing(session)
    }

    private func lockActiveAndAdvance(
        session: inout ComposingSession,
        chosenText: String,
        learningIndex: Int?
    ) -> EngineOutput {
        if let learningIndex {
            conversionProvider.commit(selectedIndex: learningIndex)
        }
        session.lockedClauses.append(LockedClause(
            kana: session.activeKana,
            romaji: session.activeRomaji,
            committedText: chosenText
        ))
        let nextKana = session.remainingKana
        let nextRomaji = session.remainingRomaji
        session.activeKana = nextKana
        session.activeRomaji = nextRomaji
        session.remainingKana = ""
        session.remainingRomaji = ""
        session.remainingPreviewText = ""
        session.isRangeAdjusted = true

        let leftContext = String((session.baseLeftContext + session.literalPrefix + session.lockedClausesText).suffix(40))
        let result = conversionProvider.convertKana(nextKana, rawRomaji: nextRomaji, leftContext: leftContext)
        session.candidates = result.candidates.isEmpty ? [nextRomaji] : result.candidates
        session.selectedIndex = 0
        return renderComposing(session)
    }

    private func stepBackToPreviousClause(session: inout ComposingSession) -> EngineOutput {
        guard let previous = session.lockedClauses.popLast() else {
            return EngineOutput(handled: true)
        }
        let newRemainingKana = session.activeKana + session.remainingKana
        let newRemainingRomaji = session.activeRomaji + session.remainingRomaji
        session.activeKana = previous.kana
        session.activeRomaji = previous.romaji
        session.remainingKana = newRemainingKana
        session.remainingRomaji = newRemainingRomaji
        session.isRangeAdjusted = true

        let leftContext = String((session.baseLeftContext + session.literalPrefix + session.lockedClausesText).suffix(40))
        if newRemainingKana.isEmpty {
            session.remainingPreviewText = ""
        } else {
            let previewResult = conversionProvider.convertKana(
                newRemainingKana,
                rawRomaji: newRemainingRomaji,
                leftContext: String((leftContext + previous.committedText).suffix(40))
            )
            session.remainingPreviewText = previewResult.candidates.first ?? newRemainingKana
        }

        let activeResult = conversionProvider.convertKana(
            previous.kana,
            rawRomaji: previous.romaji,
            leftContext: leftContext
        )
        session.candidates = activeResult.candidates.isEmpty ? [previous.romaji] : activeResult.candidates
        if let prevIndex = session.candidates.firstIndex(of: previous.committedText) {
            session.selectedIndex = prevIndex
        } else {
            session.selectedIndex = 0
        }
        return renderComposing(session)
    }

    private func shiftLiteralPrefix(session: inout ComposingSession, delta: Int) -> EngineOutput {
        session.literalPrefixCount += delta
        session.isRangeAdjusted = true
        session.lockedClauses = []
        session.remainingKana = ""
        session.remainingRomaji = ""
        session.remainingPreviewText = ""

        let converting = session.convertingRomaji
        let leftContext = String((session.baseLeftContext + session.literalPrefix).suffix(40))
        let result = conversionProvider.convert(romaji: converting, leftContext: leftContext)
        session.activeRomaji = converting
        session.activeKana = result.hiragana.isEmpty ? converting : result.hiragana
        session.candidates = result.candidates.isEmpty ? [converting] : result.candidates
        session.selectedIndex = 0
        return renderComposing(session)
    }

    private func renderComposing(_ session: ComposingSession, replacementRange: TextReplacementRange? = nil) -> EngineOutput {
        state = .composing(session)
        let textEffect: EngineEffect = session.hasMultipleSegments
            ? .setMarkedSegments(session.markedSegments, replacementRange: replacementRange)
            : .setMarkedText(text: session.selectedCandidate, replacementRange: replacementRange)
        return EngineOutput(
            handled: true,
            effects: [
                textEffect,
                .showCandidates(session.displayState),
            ]
        )
    }

    private func enterRegistration(from session: ComposingSession) -> EngineOutput {
        let reg = RegistrationSession(
            parentSession: session,
            targetReading: session.readingHiragana,
            wordText: "",
            subConversion: nil,
            errorMessage: nil
        )
        return renderRegistration(reg)
    }

    private func renderRegistration(_ session: RegistrationSession) -> EngineOutput {
        state = .registering(session)
        return EngineOutput(
            handled: true,
            effects: [
                .setMarkedText(text: session.markedText, replacementRange: nil),
                .showRegistration(session.displayState),
            ]
        )
    }

    private func returnToParentComposing(_ parent: ComposingSession) -> EngineOutput {
        conversionProvider.stopComposition()
        return renderComposing(parent)
    }

    private func handleRegistering(_ event: ImoEvent, session: RegistrationSession) -> EngineOutput {
        var reg = session

        switch event {
        case .deactivate, .commitComposition, .mouseDown:
            let original = reg.parentSession.originalRomaji
            conversionProvider.stopComposition()
            buffer.reset()
            lastCommittedContext = ""
            state = .passthrough
            return EngineOutput(
                handled: false,
                effects: [
                    .insertText(original),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .cancelComposition:
            conversionProvider.stopComposition()
            buffer.reset()
            lastCommittedContext = ""
            state = .passthrough
            return EngineOutput(handled: false, effects: [.stopConversion, .hideCandidates])

        case .activate, .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout, .terminalPrecedingTextResolved:
            return EngineOutput(handled: false)

        default:
            break
        }

        if var sub = reg.subConversion {
            switch event {
            case .space(let shift):
                return cycleSubConversion(reg: &reg, sub: &sub, delta: shift ? -1 : 1)

            case .controlN, .downArrow:
                return cycleSubConversion(reg: &reg, sub: &sub, delta: 1)

            case .controlP, .upArrow:
                return cycleSubConversion(reg: &reg, sub: &sub, delta: -1)

            case .returnKey, .controlM, .controlJ:
                conversionProvider.commit(selectedIndex: sub.selectedIndex)
                conversionProvider.stopComposition()
                reg.wordText += sub.selectedCandidate
                reg.subConversion = nil
                reg.errorMessage = nil
                return renderRegistration(reg)

            case .escape, .controlBracketLeft, .controlG:
                conversionProvider.stopComposition()
                reg.wordText += sub.originalRomaji
                reg.subConversion = nil
                reg.errorMessage = nil
                return renderRegistration(reg)

            case .backspace, .controlH:
                conversionProvider.stopComposition()
                reg.subConversion = nil
                reg.errorMessage = nil
                return renderRegistration(reg)

            case .character(let ch, let modifiers):
                let hasShortcutModifier = modifiers.contains(.command)
                    || modifiers.contains(.control)
                    || modifiers.contains(.option)
                guard !hasShortcutModifier else {
                    return EngineOutput(handled: true)
                }
                if let scalar = ch.unicodeScalars.first,
                   ch.unicodeScalars.count == 1,
                   (0x31...0x39).contains(scalar.value)
                {
                    let slotOffset = Int(scalar.value - 0x31)
                    let clampedSelected = max(0, min(sub.selectedIndex, max(0, sub.candidates.count - 1)))
                    let pageStart = (clampedSelected / Self.candidatePageSize) * Self.candidatePageSize
                    let targetIndex = pageStart + slotOffset
                    guard targetIndex < sub.candidates.count else {
                        return EngineOutput(handled: true)
                    }
                    conversionProvider.commit(selectedIndex: targetIndex)
                    conversionProvider.stopComposition()
                    reg.wordText += sub.candidates[targetIndex]
                    reg.subConversion = nil
                    reg.errorMessage = nil
                    return renderRegistration(reg)
                }
                guard Self.isPrintableRegistrationCharacter(ch) else {
                    return EngineOutput(handled: true)
                }
                conversionProvider.commit(selectedIndex: sub.selectedIndex)
                conversionProvider.stopComposition()
                reg.wordText += sub.selectedCandidate
                reg.wordText.append(ch)
                reg.subConversion = nil
                reg.errorMessage = nil
                return renderRegistration(reg)

            case .commandV:
                conversionProvider.commit(selectedIndex: sub.selectedIndex)
                conversionProvider.stopComposition()
                reg.wordText += sub.selectedCandidate
                reg.subConversion = nil
                if let raw = readClipboardText() {
                    let sanitized = Self.sanitizeClipboardText(raw)
                    if !sanitized.isEmpty {
                        reg.wordText += sanitized
                    }
                }
                reg.errorMessage = nil
                return renderRegistration(reg)

            default:
                return EngineOutput(handled: true)
            }
        }

        switch event {
        case .controlJ:
            let tail = Self.trailingRomaji(in: reg.wordText)
            guard !tail.isEmpty else {
                return EngineOutput(handled: true)
            }
            reg.wordText.removeLast(tail.count)
            let result = conversionProvider.convert(romaji: tail, leftContext: String(reg.wordText.suffix(40)))
            let candidates = result.candidates.isEmpty ? [tail] : result.candidates
            reg.subConversion = SubConversion(
                originalRomaji: tail,
                candidates: candidates,
                selectedIndex: 0
            )
            reg.errorMessage = nil
            return renderRegistration(reg)

        case .returnKey, .controlM:
            if reg.wordText.isEmpty {
                return returnToParentComposing(reg.parentSession)
            }
            do {
                try registerUserWord(reg.targetReading, reg.wordText)
            } catch {
                reg.errorMessage = "\(error)"
                return renderRegistration(reg)
            }
            if !reg.parentSession.remainingKana.isEmpty {
                var parent = reg.parentSession
                return lockActiveAndAdvance(session: &parent, chosenText: reg.wordText, learningIndex: nil)
            }
            let committed = reg.parentSession.literalPrefix + reg.parentSession.lockedClausesText + reg.wordText
            conversionProvider.stopComposition()
            updateCommittedContext(committed)
            buffer.reset()
            state = .passthrough
            return EngineOutput(
                handled: true,
                effects: [
                    .insertText(committed),
                    .stopConversion,
                    .hideCandidates,
                ]
            )

        case .escape, .controlBracketLeft, .controlG:
            return returnToParentComposing(reg.parentSession)

        case .backspace, .controlH:
            if !reg.wordText.isEmpty {
                reg.wordText.removeLast()
            }
            reg.errorMessage = nil
            return renderRegistration(reg)

        case .space:
            reg.wordText.append(" ")
            reg.errorMessage = nil
            return renderRegistration(reg)

        case .commandV:
            if let raw = readClipboardText() {
                let sanitized = Self.sanitizeClipboardText(raw)
                if !sanitized.isEmpty {
                    reg.wordText += sanitized
                    reg.errorMessage = nil
                    return renderRegistration(reg)
                }
            }
            return EngineOutput(handled: true)

        case .character(let ch, let modifiers):
            let hasShortcutModifier = modifiers.contains(.command)
                || modifiers.contains(.control)
                || modifiers.contains(.option)
            guard !hasShortcutModifier, Self.isPrintableRegistrationCharacter(ch) else {
                return EngineOutput(handled: true)
            }
            reg.wordText.append(ch)
            reg.errorMessage = nil
            return renderRegistration(reg)

        default:
            return EngineOutput(handled: true)
        }
    }

    private func cycleSubConversion(reg: inout RegistrationSession, sub: inout SubConversion, delta: Int) -> EngineOutput {
        guard !sub.candidates.isEmpty else {
            return renderRegistration(reg)
        }
        let count = sub.candidates.count
        sub.selectedIndex = (sub.selectedIndex + delta + count) % count
        reg.subConversion = sub
        reg.errorMessage = nil
        return renderRegistration(reg)
    }

    private static func bypassesSecureInputGuard(_ event: ImoEvent) -> Bool {
        switch event {
        case .activate, .deactivate, .commitComposition, .cancelComposition,
             .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout,
             .terminalPrecedingTextResolved:
            return true
        default:
            return false
        }
    }

    private func handleSecureInput() -> EngineOutput {
        buffer.reset()
        lastCommittedContext = ""
        switch state {
        case .passthrough:
            return EngineOutput(handled: false)
        case .resolvingTerminalPrecedingText:
            state = .passthrough
            conversionProvider.stopComposition()
            return EngineOutput(
                handled: false,
                effects: [
                    .setMarkedText(text: "", replacementRange: nil),
                    .stopConversion,
                    .hideCandidates,
                ]
            )
        case .deletingTerminalRomaji(let clearingPlaceholder, _, _, _):
            state = .passthrough
            conversionProvider.stopComposition()
            var effects: [EngineEffect] = [.stopConversion, .hideCandidates]
            if clearingPlaceholder {
                effects.insert(.setMarkedText(text: "", replacementRange: nil), at: 0)
            }
            return EngineOutput(handled: false, effects: effects)
        case .composing, .registering:
            state = .passthrough
            conversionProvider.stopComposition()
            return EngineOutput(
                handled: false,
                effects: [
                    .setMarkedText(text: "", replacementRange: nil),
                    .stopConversion,
                    .hideCandidates,
                ]
            )
        }
    }

    private static func trailingRomaji(in text: String) -> String {
        var buffer = RomajiBuffer()
        for ch in text {
            if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, (0x41...0x5A).contains(scalar.value) {
                buffer.reset()
                continue
            }
            buffer.record(character: ch)
        }
        return buffer.text
    }

    private static func isPrintableRegistrationCharacter(_ ch: Character) -> Bool {
        !ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    }

    private static func sanitizeClipboardText(_ raw: String) -> String {
        raw.trimmingCharacters(in: .newlines)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    private func moveSelection(session: inout ComposingSession, delta: Int) -> EngineOutput {
        guard !session.candidates.isEmpty else {
            return EngineOutput(handled: true)
        }
        let count = session.candidates.count
        session.selectedIndex = (session.selectedIndex + delta + count) % count
        return renderComposing(session)
    }

    private func effectiveLeftContext(from context: ClientQueryContext, replacingCount: Int) -> String {
        if !context.leftContext.isEmpty {
            return String(context.leftContext.suffix(40))
        }
        guard let preceding = context.precedingText, preceding.count > replacingCount else {
            return ""
        }
        let end = preceding.index(preceding.endIndex, offsetBy: -replacingCount)
        return String(preceding[..<end].suffix(40))
    }

    private func updateCommittedContext(_ text: String) {
        lastCommittedContext = String((lastCommittedContext + text).suffix(40))
    }
}
