import ImoCore
import Testing

private final class StubConversionProvider: ConversionProviding {
    var stubbedResults: [String: [String]] = [:]
    var lastLeftContext: String = ""
    var committedIndices: [Int] = []
    var stopCount: Int = 0

    func convert(romaji: String, leftContext: String) -> ConversionResultSet {
        lastLeftContext = leftContext
        let candidates = stubbedResults[romaji] ?? ["[\(romaji)]", romaji]
        return ConversionResultSet(
            candidates: candidates,
            originalRomaji: romaji,
            hiragana: romaji,
            katakana: romaji,
            usedZenzai: false,
            elapsedMilliseconds: 0.1
        )
    }

    func commit(selectedIndex: Int) {
        committedIndices.append(selectedIndex)
    }

    func stopComposition() {
        stopCount += 1
    }
}

@Suite("InputSessionEngine")
struct InputSessionEngineTests {
    @Test("Passes through all normal ASCII and delimiter keys untouched")
    func passthroughLeavesNormalKeysUntouched() {
        let stub = StubConversionProvider()
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: 0,
                    selectedRangeLength: 0,
                    precedingText: "",
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "git push shiteoite" {
            let event: ImoEvent = ch == " " ? .space(shift: false) : .character(ch, modifiers: [])
            let output = engine.handle(event)
            #expect(!output.handled)
            #expect(output.effects.isEmpty)
        }
        #expect(engine.buffer.text == "shiteoite")
    }

    @Test("Cocoa native conversion supports cycling, auto-commit, and Esc restore")
    func cocoaConversionLifecycle() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "シテオイテ", "shiteoite"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: 18,
                    selectedRangeLength: 0,
                    precedingText: "git push \(buffer.text)",
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "shiteoite" {
            _ = engine.handle(.character(ch, modifiers: []))
        }

        let trigger = engine.handle(.controlJ)
        #expect(trigger.handled)
        #expect(stub.lastLeftContext == "git push ")
        #expect(trigger.effects.contains(.setMarkedText(text: "しておいて", replacementRange: TextReplacementRange(location: 9, length: 9))))

        let next = engine.handle(.space(shift: false))
        #expect(next.effects.contains(.setMarkedText(text: "シテオイテ", replacementRange: nil)))

        let prev = engine.handle(.space(shift: true))
        #expect(prev.effects.contains(.setMarkedText(text: "しておいて", replacementRange: nil)))

        let autoCommit = engine.handle(.character("k", modifiers: []))
        #expect(autoCommit.handled)
        #expect(autoCommit.effects.contains(.insertText("しておいて")))
        #expect(autoCommit.effects.contains(.insertText("k")))
        #expect(engine.buffer.text == "k")
        #expect(engine.state == .passthrough)

        let escTrigger = engine.handle(.controlJ)
        #expect(escTrigger.handled)
        let esc = engine.handle(.escape)
        #expect(esc.handled)
        #expect(esc.effects.contains(.insertText("k")))
        #expect(engine.state == .passthrough)
    }

    @Test("Terminal conversion waits for FIFO sentinel before setMarkedText and replays queued keys")
    func terminalSentinelOrdering() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "shiteoite"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "shiteoite" {
            _ = engine.handle(.character(ch, modifiers: []))
        }

        let trigger = engine.handle(.controlJ)
        #expect(trigger.handled)
        #expect(trigger.effects == [
            .setMarkedText(text: InputSessionEngine.terminalPlaceholderMarkedText, replacementRange: nil),
            .postTerminalDeletes(count: 10, romaji: "shiteoite"),
        ])

        let keyUpBeforeClear = engine.handle(.syntheticDelete(keyUp: true))
        #expect(!keyUpBeforeClear.handled)
        #expect(keyUpBeforeClear.effects.isEmpty)

        let placeholderClear = engine.handle(.syntheticDelete(keyUp: false))
        #expect(placeholderClear.handled)
        #expect(placeholderClear.effects == [.setMarkedText(text: "", replacementRange: nil)])
        let keyUpAfterClear = engine.handle(.syntheticDelete(keyUp: true))
        #expect(!keyUpAfterClear.handled)
        #expect(keyUpAfterClear.effects.isEmpty)

        for _ in 0..<9 {
            let delDown = engine.handle(.syntheticDelete(keyUp: false))
            #expect(!delDown.handled)
            #expect(delDown.effects.isEmpty)
            let delUp = engine.handle(.syntheticDelete(keyUp: true))
            #expect(!delUp.handled)
        }

        let fastKey = engine.handle(.character("a", modifiers: []))
        #expect(fastKey.handled)
        #expect(fastKey.effects.isEmpty)

        let sentinel = engine.handle(.syntheticSentinel(keyUp: false))
        #expect(sentinel.handled)
        #expect(sentinel.effects.first == .setMarkedText(text: "しておいて", replacementRange: nil))
        #expect(sentinel.effects.contains(.replayQueuedEvent(.character("a", modifiers: []))))
    }

    @Test("Terminal conversion requests accessibility permission when untrusted")
    func terminalUntrustedRequestsPermission() {
        let stub = StubConversionProvider()
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { false }
        )

        for ch in "test" {
            _ = engine.handle(.character(ch, modifiers: []))
        }

        let trigger = engine.handle(.controlJ)
        #expect(trigger.handled)
        #expect(trigger.effects == [
            .setMarkedText(text: "", replacementRange: nil),
            .requestAccessibilityPermission,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.isEmpty)
    }

    @Test("Empty buffer Ctrl+J passes through untouched")
    func emptyBufferCtrlJPassesThrough() {
        let stub = StubConversionProvider()
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        let output = engine.handle(.controlJ)
        #expect(!output.handled)
        #expect(output.effects.isEmpty)
    }

    @Test("Terminal conversion accepts XPC-stripped plain backspace events and queues extras")
    func terminalAcceptsUntaggedBackspacesOverXPC() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "shiteoite"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "shiteoite" {
            _ = engine.handle(.character(ch, modifiers: []))
        }

        let trigger = engine.handle(.controlJ)
        #expect(trigger.handled)
        #expect(trigger.effects == [
            .setMarkedText(text: InputSessionEngine.terminalPlaceholderMarkedText, replacementRange: nil),
            .postTerminalDeletes(count: 10, romaji: "shiteoite"),
        ])

        let placeholderClear = engine.handle(.backspace)
        #expect(placeholderClear.handled)
        #expect(placeholderClear.effects == [.setMarkedText(text: "", replacementRange: nil)])

        for _ in 0..<9 {
            let bs = engine.handle(.backspace)
            #expect(!bs.handled)
            #expect(bs.effects.isEmpty)
        }

        let extraBS = engine.handle(.backspace)
        #expect(extraBS.handled)
        #expect(extraBS.effects.isEmpty)

        let extraChar = engine.handle(.character("x", modifiers: []))
        #expect(extraChar.handled)
        #expect(extraChar.effects.isEmpty)

        let sentinel = engine.handle(.syntheticSentinel(keyUp: false))
        #expect(sentinel.handled)
        #expect(sentinel.effects.first == .setMarkedText(text: "しておいて", replacementRange: nil))
        #expect(sentinel.effects.contains(.replayQueuedEvent(.backspace)))
        #expect(sentinel.effects.contains(.replayQueuedEvent(.character("x", modifiers: []))))
    }

    @Test("Terminal timeout applies marked text when all deletes finished, otherwise aborts")
    func terminalTimeoutBehaviorDependsOnRemainingDeletes() {
        let stub = StubConversionProvider()
        stub.stubbedResults["abc"] = ["あ", "abc"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<4 {
            _ = engine.handle(.backspace)
        }

        let recoveredAtZero = engine.handle(.terminalDeleteTimeout)
        #expect(recoveredAtZero.effects.first == .setMarkedText(text: "あ", replacementRange: nil))
        guard case .composing = engine.state else {
            Issue.record("Expected composing state when timeout fires with remainingDeletes == 0")
            return
        }

        _ = engine.handle(.escape)
        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        _ = engine.handle(.backspace)
        _ = engine.handle(.backspace)

        let aborted = engine.handle(.terminalDeleteTimeout)
        #expect(aborted.effects == [.stopConversion, .hideCandidates])
        #expect(engine.state == .passthrough)
    }

    @Test("Ctrl+J during composing commits selected candidate without leaking newline")
    func controlJWhileComposingCommitsAndConsumesEvent() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "シテオイテ"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "shiteoite" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<10 {
            _ = engine.handle(.backspace)
        }
        _ = engine.handle(.syntheticSentinel(keyUp: false))

        let commit = engine.handle(.controlJ)
        #expect(commit.handled)
        #expect(commit.effects == [
            .insertText("しておいて"),
            .commitLearning(selectedIndex: 0),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.lastCommittedContext == "しておいて")
        #expect(stub.committedIndices == [0])
        #expect(stub.stopCount == 1)
    }

    @Test("cancelComposition cleans up active sessions without inserting text")
    func cancelCompositionResetsAllStates() {
        let stub = StubConversionProvider()
        stub.stubbedResults["abc"] = ["あ", "abc"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        let passthroughCancel = engine.handle(.cancelComposition)
        #expect(!passthroughCancel.handled)
        #expect(passthroughCancel.effects.isEmpty)
        #expect(engine.buffer.isEmpty)
        #expect(engine.lastCommittedContext.isEmpty)

        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let deletingCancel = engine.handle(.cancelComposition)
        #expect(!deletingCancel.handled)
        #expect(deletingCancel.effects == [
            .setMarkedText(text: "", replacementRange: nil),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(stub.stopCount == 1)

        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<4 {
            _ = engine.handle(.backspace)
        }
        _ = engine.handle(.syntheticSentinel(keyUp: false))
        let composingCancel = engine.handle(.cancelComposition)
        #expect(!composingCancel.handled)
        #expect(composingCancel.effects == [.stopConversion, .hideCandidates])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.isEmpty)
        #expect(engine.lastCommittedContext.isEmpty)
        #expect(stub.committedIndices.isEmpty)
        #expect(stub.stopCount == 2)
    }

    @Test("Aborting while clearingPlaceholder always clears placeholder marked text")
    func exitsWhileClearingPlaceholderClearMarkedText() {
        let exitEvents: [ImoEvent] = [
            .terminalDeleteTimeout,
            .cancelComposition,
            .deactivate,
            .commitComposition,
        ]
        for exitEvent in exitEvents {
            let stub = StubConversionProvider()
            stub.stubbedResults["abc"] = ["あ", "abc"]
            let engine = InputSessionEngine(
                conversionProvider: stub,
                queryClient: { _ in
                    ClientQueryContext(
                        bundleIdentifier: "com.mitchellh.ghostty",
                        selectedRangeLocation: nil,
                        selectedRangeLength: 0,
                        precedingText: nil,
                        leftContext: ""
                    )
                },
                isAccessibilityTrusted: { true }
            )

            for ch in "abc" {
                _ = engine.handle(.character(ch, modifiers: []))
            }
            _ = engine.handle(.controlJ)

            let out = engine.handle(exitEvent)
            #expect(!out.handled)
            #expect(out.effects == [
                .setMarkedText(text: "", replacementRange: nil),
                .stopConversion,
                .hideCandidates,
            ])
            #expect(engine.state == .passthrough)
            #expect(engine.buffer.isEmpty)
            #expect(stub.stopCount == 1)
        }
    }

    @Test("Standalone and auto-commit period converts cleanly to Japanese period")
    func standaloneAndAutoCommitPeriod() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "shiteoite"]
        stub.stubbedResults["."] = ["。", "．", "・", "."]

        var doc = ""
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: doc.utf16.count,
                    selectedRangeLength: 0,
                    precedingText: doc,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        doc = "."
        _ = engine.handle(.character(".", modifiers: []))
        let standalone = engine.handle(.controlJ)
        #expect(standalone.handled)
        #expect(standalone.effects.contains(.setMarkedText(text: "。", replacementRange: TextReplacementRange(location: 0, length: 1))))
        _ = engine.handle(.returnKey)

        doc = "shiteoite"
        for ch in "shiteoite" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let autoCommitPeriod = engine.handle(.character(".", modifiers: []))
        #expect(autoCommitPeriod.handled)
        #expect(autoCommitPeriod.effects.contains(.insertText("しておいて")))
        #expect(autoCommitPeriod.effects.contains(.insertText(".")))
        #expect(engine.buffer.text == ".")

        doc = "しておいて."
        let convertPeriod = engine.handle(.controlJ)
        #expect(convertPeriod.handled)
        #expect(convertPeriod.effects.contains(.setMarkedText(text: "。", replacementRange: TextReplacementRange(location: 5, length: 1))))
    }

    @Test("Number keys 1-9 select visible page candidate while out-of-range digits are ignored and 0 auto-commits")
    func numberKeysSelectCandidateOnCurrentPage() {
        let stub = StubConversionProvider()
        stub.stubbedResults["abc"] = (1...12).map { "c\($0)" }
        stub.stubbedResults["xyz"] = ["x1", "x2", "x3"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        func beginComposing(_ text: String) {
            for ch in text {
                _ = engine.handle(.character(ch, modifiers: []))
            }
            _ = engine.handle(.controlJ)
            for _ in 0..<(text.count + 1) {
                _ = engine.handle(.backspace)
            }
            _ = engine.handle(.syntheticSentinel(keyUp: false))
        }

        beginComposing("abc")
        let selectSecond = engine.handle(.character("2", modifiers: []))
        #expect(selectSecond.handled)
        #expect(selectSecond.effects == [
            .insertText("c2"),
            .commitLearning(selectedIndex: 1),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.isEmpty)
        #expect(stub.committedIndices.last == 1)

        beginComposing("abc")
        for _ in 0..<9 {
            _ = engine.handle(.space(shift: false))
        }
        let selectPage2Third = engine.handle(.character("3", modifiers: []))
        #expect(selectPage2Third.handled)
        #expect(selectPage2Third.effects == [
            .insertText("c12"),
            .commitLearning(selectedIndex: 11),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.isEmpty)
        #expect(stub.committedIndices.last == 11)

        beginComposing("xyz")
        let outOfRange = engine.handle(.character("5", modifiers: []))
        #expect(outOfRange.handled)
        #expect(outOfRange.effects.isEmpty)
        guard case .composing = engine.state else {
            Issue.record("Expected composing state to remain active for out-of-range digit")
            return
        }

        let zeroAutoCommit = engine.handle(.character("0", modifiers: []))
        #expect(zeroAutoCommit.handled)
        #expect(zeroAutoCommit.effects == [
            .insertText("x1"),
            .insertText("0"),
            .commitLearning(selectedIndex: 0),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.text == "0")
    }
}
