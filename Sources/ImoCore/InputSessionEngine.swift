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
    case controlBracketLeft
    case space(shift: Bool)
    case returnKey
    case escape
    case backspace
    case tab
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow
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

public enum EngineEffect: Sendable, Equatable {
    case setMarkedText(text: String, replacementRange: TextReplacementRange?)
    case insertText(String)
    case showCandidates(CandidateDisplayState)
    case hideCandidates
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

    public init(
        bundleIdentifier: String?,
        selectedRangeLocation: Int?,
        selectedRangeLength: Int,
        precedingText: String?,
        leftContext: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.selectedRangeLocation = selectedRangeLocation
        self.selectedRangeLength = selectedRangeLength
        self.precedingText = precedingText
        self.leftContext = leftContext
    }
}

public final class InputSessionEngine {
    public static let terminalPlaceholderMarkedText = "\u{200B}"
    public static let candidatePageSize = 9

    public struct ComposingSession: Sendable, Equatable {
        public let originalRomaji: String
        public let candidates: [String]
        public var selectedIndex: Int
        public let replacementRange: TextReplacementRange?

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

    public enum State: Sendable, Equatable {
        case passthrough
        case deletingTerminalRomaji(
            clearingPlaceholder: Bool,
            remainingDeletes: Int,
            session: ComposingSession,
            pendingEvents: [ImoEvent]
        )
        case composing(ComposingSession)
    }

    public private(set) var buffer = RomajiBuffer()
    public private(set) var state: State = .passthrough
    public private(set) var lastCommittedContext: String = ""

    private let conversionProvider: any ConversionProviding
    private let queryClient: (RomajiBuffer) -> ClientQueryContext
    private let isAccessibilityTrusted: () -> Bool

    public init(
        conversionProvider: any ConversionProviding,
        queryClient: @escaping (RomajiBuffer) -> ClientQueryContext,
        isAccessibilityTrusted: @escaping () -> Bool
    ) {
        self.conversionProvider = conversionProvider
        self.queryClient = queryClient
        self.isAccessibilityTrusted = isAccessibilityTrusted
    }

    public func handle(_ event: ImoEvent) -> EngineOutput {
        switch state {
        case .passthrough:
            return handlePassthrough(event)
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
             .navigationOrDelete, .otherModifiedKey,
             .controlN, .controlP, .controlM, .controlBracketLeft:
            buffer.reset()
            return EngineOutput(handled: false)

        case .mouseDown:
            buffer.reset()
            lastCommittedContext = ""
            return EngineOutput(handled: false)

        case .activate, .deactivate, .commitComposition, .cancelComposition:
            buffer.reset()
            lastCommittedContext = ""
            return EngineOutput(handled: false)

        case .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout:
            return EngineOutput(handled: false)
        }
    }

    private func startConversion() -> EngineOutput {
        guard !buffer.isEmpty else {
            return EngineOutput(handled: false)
        }

        let context = queryClient(buffer)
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
            let session = ComposingSession(
                originalRomaji: matchedRomaji,
                candidates: candidates,
                selectedIndex: 0,
                replacementRange: range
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
            let session = ComposingSession(
                originalRomaji: romaji,
                candidates: candidates,
                selectedIndex: 0,
                replacementRange: nil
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

        case .activate, .mouseDown:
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
            return shift
                ? moveSelection(session: &mutableSession, delta: -1)
                : moveSelection(session: &mutableSession, delta: 1)

        case .controlN, .downArrow:
            return moveSelection(session: &mutableSession, delta: 1)

        case .controlP, .upArrow:
            return moveSelection(session: &mutableSession, delta: -1)

        case .returnKey, .controlM, .controlJ:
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

        case .escape, .controlBracketLeft:
            let original = session.originalRomaji
            conversionProvider.stopComposition()
            buffer.reset()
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
                conversionProvider.commit(selectedIndex: targetIndex)
                conversionProvider.stopComposition()
                updateCommittedContext(chosen)
                buffer.reset()
                state = .passthrough
                return EngineOutput(
                    handled: true,
                    effects: [
                        .insertText(chosen),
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

        case .tab, .leftArrow, .rightArrow, .navigationOrDelete,
             .otherModifiedKey, .controlH:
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

        case .activate, .syntheticDelete, .syntheticSentinel, .terminalDeleteTimeout:
            return EngineOutput(handled: false)
        }
    }

    private func moveSelection(session: inout ComposingSession, delta: Int) -> EngineOutput {
        guard !session.candidates.isEmpty else {
            return EngineOutput(handled: true)
        }
        let count = session.candidates.count
        session.selectedIndex = (session.selectedIndex + delta + count) % count
        state = .composing(session)
        return EngineOutput(
            handled: true,
            effects: [
                .setMarkedText(text: session.selectedCandidate, replacementRange: nil),
                .showCandidates(session.displayState),
            ]
        )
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
