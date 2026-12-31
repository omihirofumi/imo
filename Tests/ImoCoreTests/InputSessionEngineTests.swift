import Foundation
import ImoCore
import Testing

private final class StubConversionProvider: ConversionProviding {
    var stubbedResults: [String: [String]] = [:]
    var stubbedHiragana: [String: String] = [:]
    var lastLeftContext: String = ""
    var committedIndices: [Int] = []
    var stopCount: Int = 0

    func convert(romaji: String, leftContext: String) -> ConversionResultSet {
        lastLeftContext = leftContext
        let candidates = stubbedResults[romaji] ?? ["[\(romaji)]", romaji]
        return ConversionResultSet(
            candidates: candidates,
            originalRomaji: romaji,
            hiragana: stubbedHiragana[romaji] ?? romaji,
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
        #expect(engine.buffer.text == "k")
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

    @Test("Ctrl+J during composing switches kanji to hiragana, then commits hiragana on second press")
    func controlJWhileComposingCommitsAndConsumesEvent() {
        let stub = StubConversionProvider()
        stub.stubbedResults["shiteoite"] = ["しておいて", "シテオイテ"]
        stub.stubbedHiragana["shiteoite"] = "しておいて"
        stub.stubbedResults["henkan"] = ["変換", "へんかん"]
        stub.stubbedHiragana["henkan"] = "へんかん"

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

        for ch in "henkan" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<7 {
            _ = engine.handle(.backspace)
        }
        _ = engine.handle(.syntheticSentinel(keyUp: false))

        let toHiragana = engine.handle(.controlJ)
        #expect(toHiragana.handled)
        #expect(toHiragana.effects.contains(.setMarkedText(text: "へんかん", replacementRange: nil)))
        guard case .composing = engine.state else {
            Issue.record("Expected first Ctrl+J on kanji candidate to stay in .composing with hiragana selected")
            return
        }

        let commitHiragana = engine.handle(.controlJ)
        #expect(commitHiragana.handled)
        #expect(commitHiragana.effects.contains(.insertText("へんかん")))
        #expect(engine.state == .passthrough)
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

    @Test("Cycling past the last candidate enters SKK registration with recursive conversion and commits")
    func skkEndOfCandidatesRegistrationWithRecursiveConversion() {
        let stub = StubConversionProvider()
        stub.stubbedResults["atohenkan"] = ["候補1", "候補2"]
        stub.stubbedHiragana["atohenkan"] = "あとへんかん"
        stub.stubbedResults["ato"] = ["後", "跡"]
        stub.stubbedResults["henkan"] = ["返還", "変換", "変革"]

        var registered: [(String, String)] = []
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: buffer.utf16Count,
                    selectedRangeLength: 0,
                    precedingText: buffer.text,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true },
            registerUserWord: { reading, word in
                registered.append((reading, word))
            }
        )

        for ch in "atohenkan" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        _ = engine.handle(.space(shift: false))
        let enterReg = engine.handle(.space(shift: false))
        #expect(enterReg.handled)
        #expect(enterReg.effects == [
            .setMarkedText(text: "▼あとへんかん【】", replacementRange: nil),
            .showRegistration(RegistrationDisplayState(
                targetReading: "あとへんかん",
                committedWord: "",
                subConversion: nil,
                errorMessage: nil
            )),
        ])

        for ch in "ato" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        let sub1 = engine.handle(.controlJ)
        #expect(sub1.effects.contains(.setMarkedText(text: "▼あとへんかん【後】", replacementRange: nil)))
        let sub1Commit = engine.handle(.returnKey)
        #expect(sub1Commit.effects.contains(.setMarkedText(text: "▼あとへんかん【後】", replacementRange: nil)))
        #expect(registered.isEmpty)

        for ch in "henkan" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        let sub2 = engine.handle(.controlJ)
        #expect(sub2.effects.contains(.setMarkedText(text: "▼あとへんかん【後返還】", replacementRange: nil)))
        let sub2Pick = engine.handle(.character("2", modifiers: []))
        #expect(sub2Pick.effects.contains(.setMarkedText(text: "▼あとへんかん【後変換】", replacementRange: nil)))
        #expect(registered.isEmpty)

        let finish = engine.handle(.returnKey)
        #expect(finish.handled)
        #expect(finish.effects == [
            .insertText("後変換"),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(registered.count == 1)
        #expect(registered[0].0 == "あとへんかん")
        #expect(registered[0].1 == "後変換")
        #expect(engine.state == .passthrough)
        #expect(engine.lastCommittedContext == "後変換")
    }

    @Test("Ctrl+R enters SKK registration supporting uppercase, spaces, paste, Esc return, and error display")
    func ctrlRRegistrationEditingCancelAndErrors() {
        let stub = StubConversionProvider()
        stub.stubbedResults["pururiku"] = ["プルリク", "ぷるりく"]
        stub.stubbedHiragana["pururiku"] = "ぷるりく"

        var shouldFail = true
        var clipboard: String? = "Request\n"
        var registered: [(String, String)] = []
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true },
            registerUserWord: { reading, word in
                if shouldFail {
                    throw UserDictionaryError.readOnlyDestination("/nix/store/dict.tsv")
                }
                registered.append((reading, word))
            },
            readClipboardText: { clipboard }
        )

        for ch in "pururiku" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<9 {
            _ = engine.handle(.backspace)
        }
        _ = engine.handle(.syntheticSentinel(keyUp: false))

        let openReg = engine.handle(.controlR)
        #expect(openReg.handled)
        #expect(openReg.effects.first == .setMarkedText(text: "▼ぷるりく【】", replacementRange: nil))

        let emptyReturn = engine.handle(.returnKey)
        #expect(emptyReturn.handled)
        #expect(emptyReturn.effects.first == .setMarkedText(text: "プルリク", replacementRange: nil))
        guard case .composing = engine.state else {
            Issue.record("Expected empty Enter in registration to return to composing")
            return
        }

        _ = engine.handle(.controlR)
        for ch in "Pull" {
            _ = engine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
        }
        _ = engine.handle(.space(shift: false))
        let pasted = engine.handle(.commandV)
        #expect(pasted.effects.contains(.setMarkedText(text: "▼ぷるりく【Pull Request】", replacementRange: nil)))

        let failedSave = engine.handle(.returnKey)
        #expect(failedSave.handled)
        guard case .registering(let errReg) = engine.state else {
            Issue.record("Expected registration error to stay in .registering")
            return
        }
        #expect(errReg.errorMessage?.contains("readOnly") == true || errReg.errorMessage?.contains("書き込みできない") == true)

        let escaped = engine.handle(.escape)
        #expect(escaped.handled)
        #expect(escaped.effects.first == .setMarkedText(text: "プルリク", replacementRange: nil))
        guard case .composing = engine.state else {
            Issue.record("Expected Esc in registration to return to composing")
            return
        }

        shouldFail = false
        clipboard = "Pull Request"
        _ = engine.handle(.controlR)
        _ = engine.handle(.commandV)
        let saved = engine.handle(.returnKey)
        #expect(saved.effects == [
            .insertText("Pull Request"),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(registered.count == 1)
        #expect(registered[0].0 == "ぷるりく")
        #expect(registered[0].1 == "Pull Request")
    }

    @Test("Character-type shortcuts match macOS home-row order and cycle romaji casings")
    func characterTypeShortcutsDuringComposing() {
        let stub = StubConversionProvider()
        stub.stubbedResults["meritto"] = ["利点", "メリット"]
        stub.stubbedHiragana["meritto"] = "めりっと"

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: buffer.utf16Count,
                    selectedRangeLength: 0,
                    precedingText: buffer.text,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "meritto" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)

        let kata = engine.handle(.controlK)
        #expect(kata.effects.contains(.setMarkedText(text: "メリット", replacementRange: nil)))

        let halfKata = engine.handle(.f8)
        #expect(halfKata.effects.contains(.setMarkedText(text: "ﾒﾘｯﾄ", replacementRange: nil)))

        let fullLower = engine.handle(.controlL)
        #expect(fullLower.effects.contains(.setMarkedText(text: "ｍｅｒｉｔｔｏ", replacementRange: nil)))
        let fullUpper = engine.handle(.f9)
        #expect(fullUpper.effects.contains(.setMarkedText(text: "ＭＥＲＩＴＴＯ", replacementRange: nil)))
        let fullCap = engine.handle(.controlL)
        #expect(fullCap.effects.contains(.setMarkedText(text: "Ｍｅｒｉｔｔｏ", replacementRange: nil)))

        let halfLower = engine.handle(.controlSemicolon)
        #expect(halfLower.effects.contains(.setMarkedText(text: "meritto", replacementRange: nil)))
        let halfUpper = engine.handle(.controlQuote)
        #expect(halfUpper.effects.contains(.setMarkedText(text: "MERITTO", replacementRange: nil)))
        let halfCap = engine.handle(.f10)
        #expect(halfCap.effects.contains(.setMarkedText(text: "Meritto", replacementRange: nil)))

        let hira = engine.handle(.f6)
        #expect(hira.effects.contains(.setMarkedText(text: "めりっと", replacementRange: nil)))
        let commitHira = engine.handle(.controlJ)
        #expect(commitHira.effects.contains(.insertText("めりっと")))
        #expect(engine.state == .passthrough)
    }

    @Test("Right-edge span resizing, clause navigation, digit advance, and left-edge prefix shift")
    func spanResizingClauseNavigationAndPrefixShift() {
        let stub = StubConversionProvider()
        stub.stubbedResults["kyouha"] = ["今日は"]
        stub.stubbedHiragana["kyouha"] = "きょうは"
        stub.stubbedResults["きょう"] = ["今日", "京"]
        stub.stubbedResults["は"] = ["は", "葉"]
        stub.stubbedResults["きょ"] = ["虚"]
        stub.stubbedResults["うは"] = ["うは"]
        stub.stubbedResults["mainburanchi"] = ["まいんぶらんち"]
        stub.stubbedHiragana["mainburanchi"] = "まいんぶらんち"
        stub.stubbedResults["buranchi"] = ["ブランチ", "ぶらんち"]
        stub.stubbedHiragana["buranchi"] = "ぶらんち"

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: buffer.utf16Count,
                    selectedRangeLength: 0,
                    precedingText: buffer.text,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        // Unadjusted Left/Right arrow still commits and passes through.
        for ch in "kyouha" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let unadjustedRight = engine.handle(.rightArrow)
        #expect(!unadjustedRight.handled)
        #expect(unadjustedRight.effects.contains(.insertText("今日は")))

        // Shift+Left enters range-adjusted mode, emits thick/single segments, and navigates clauses.
        for ch in "kyouha" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let shrink = engine.handle(.shiftLeftArrow)
        #expect(shrink.handled)
        #expect(shrink.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "今日", isFocused: true),
            MarkedTextSegment(text: "は", isFocused: false),
        ], replacementRange: nil)))

        let shrinkMore = engine.handle(.controlB)
        #expect(shrinkMore.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "虚", isFocused: true),
            MarkedTextSegment(text: "うは", isFocused: false),
        ], replacementRange: nil)))

        let expand = engine.handle(.controlF)
        #expect(expand.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "今日", isFocused: true),
            MarkedTextSegment(text: "は", isFocused: false),
        ], replacementRange: nil)))

        // Digit 2 picks "京" and advances to remaining "は" instead of committing early.
        let pickFirstClause = engine.handle(.character("2", modifiers: []))
        #expect(pickFirstClause.handled)
        #expect(pickFirstClause.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "京", isFocused: false),
            MarkedTextSegment(text: "は", isFocused: true),
        ], replacementRange: nil)))

        // Left arrow pulls previous locked clause back into focus.
        let back = engine.handle(.leftArrow)
        #expect(back.handled)
        #expect(back.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "京", isFocused: true),
            MarkedTextSegment(text: "は", isFocused: false),
        ], replacementRange: nil)))

        let forward = engine.handle(.rightArrow)
        #expect(forward.handled)
        #expect(forward.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "京", isFocused: false),
            MarkedTextSegment(text: "は", isFocused: true),
        ], replacementRange: nil)))

        let commitAll = engine.handle(.returnKey)
        #expect(commitAll.effects.contains(.insertText("京は")))

        // Option+Right peels off literal ASCII prefix one char at a time.
        for ch in "mainburanchi" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        for _ in 0..<4 {
            _ = engine.handle(.optionRightArrow)
        }
        let optionLeft = engine.handle(.optionLeftArrow)
        #expect(optionLeft.handled)
        let optionRightAgain = engine.handle(.optionRightArrow)
        #expect(optionRightAgain.effects.contains(.setMarkedSegments([
            MarkedTextSegment(text: "main", isFocused: false),
            MarkedTextSegment(text: "ブランチ", isFocused: true),
        ], replacementRange: nil)))
        let commitPrefixed = engine.handle(.returnKey)
        #expect(commitPrefixed.effects.contains(.insertText("mainブランチ")))
    }

    @Test("Cancel restores romaji buffer so edits and additions can be reconverted together")
    func cancelRestoresBufferForEditAndReconvert() {
        let stub = StubConversionProvider()
        stub.stubbedResults["koreja"] = ["これじゃ", "koreja"]
        stub.stubbedResults["korehatesuto"] = ["これはテスト", "korehatesuto"]
        stub.stubbedHiragana["korehatesuto"] = "これはてすと"

        var doc = "git push "
        let cocoaEngine = InputSessionEngine(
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

        for ch in "koreja" {
            _ = cocoaEngine.handle(.character(ch, modifiers: []))
            doc.append(ch)
        }
        _ = cocoaEngine.handle(.controlJ)
        let cocoaEsc = cocoaEngine.handle(.escape)
        #expect(cocoaEsc.handled)
        #expect(cocoaEsc.effects.contains(.insertText("koreja")))
        #expect(cocoaEngine.state == .passthrough)
        #expect(cocoaEngine.buffer.text == "koreja")

        _ = cocoaEngine.handle(.backspace)
        doc.removeLast()
        _ = cocoaEngine.handle(.backspace)
        doc.removeLast()
        for ch in "hatesuto" {
            _ = cocoaEngine.handle(.character(ch, modifiers: []))
            doc.append(ch)
        }
        let reconvert = cocoaEngine.handle(.controlJ)
        #expect(reconvert.handled)
        #expect(stub.lastLeftContext == "git push ")
        #expect(reconvert.effects.contains(.setMarkedText(
            text: "これはテスト",
            replacementRange: TextReplacementRange(location: 9, length: 12)
        )))

        _ = cocoaEngine.handle(.shiftLeftArrow)
        let cancelCtrlG = cocoaEngine.handle(.controlG)
        #expect(cancelCtrlG.handled)
        #expect(cancelCtrlG.effects.contains(.insertText("korehatesuto")))
        #expect(cocoaEngine.state == .passthrough)
        #expect(cocoaEngine.buffer.text == "korehatesuto")

        _ = cocoaEngine.handle(.space(shift: false))
        #expect(cocoaEngine.buffer.isEmpty)

        let terminalEngine = InputSessionEngine(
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

        for ch in "koreja" {
            _ = terminalEngine.handle(.character(ch, modifiers: []))
        }
        _ = terminalEngine.handle(.controlJ)
        for _ in 0..<7 {
            _ = terminalEngine.handle(.backspace)
        }
        _ = terminalEngine.handle(.syntheticSentinel(keyUp: false))

        let cancelBracket = terminalEngine.handle(.controlBracketLeft)
        #expect(cancelBracket.handled)
        #expect(cancelBracket.effects.contains(.insertText("koreja")))
        #expect(terminalEngine.state == .passthrough)
        #expect(terminalEngine.buffer.text == "koreja")

        _ = terminalEngine.handle(.controlH)
        _ = terminalEngine.handle(.controlH)
        for ch in "hatesuto" {
            _ = terminalEngine.handle(.character(ch, modifiers: []))
        }
        let terminalReconvert = terminalEngine.handle(.controlJ)
        #expect(terminalReconvert.handled)
        #expect(terminalReconvert.effects.contains(.postTerminalDeletes(count: 13, romaji: "korehatesuto")))
    }

    @Test("Bundle Info.plist declares Latin character repertoire for ASCII capability and matches versionString")
    func bundleInfoPlistASCIICapableAndVersionSync() throws {
        let infoPlistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: infoPlistURL)
        let rawPlist = try PropertyListSerialization.propertyList(from: data, options: 0, format: nil)
        let plist = try #require(rawPlist as? [String: Any])

        let shortVersion = try #require(plist["CFBundleShortVersionString"] as? String)
        #expect(!shortVersion.isEmpty)
        #expect("Imo Version \(shortVersion)" == KanaKanjiConversionProvider.versionString)

        let topLevelRepertoire = try #require(plist["tsInputMethodCharacterRepertoireKey"] as? [String])
        #expect(topLevelRepertoire.contains("Latn"))

        let componentDict = try #require(plist["ComponentInputModeDict"] as? [String: Any])
        let modeList = try #require(componentDict["tsInputModeListKey"] as? [String: Any])
        let asciiMode = try #require(modeList["io.github.omihirofumi.inputmethod.Imo.Ascii"] as? [String: Any])
        #expect(asciiMode["tsInputModeScriptKey"] as? String == "smRoman")
        #expect(asciiMode["TISIntendedLanguage"] as? String == "ja")
        let modeRepertoire = try #require(asciiMode["tsInputModeCharacterRepertoireKey"] as? [String])
        #expect(modeRepertoire.contains("Latn"))
    }

    @Test("Secure Event Input passes through keys, ignores Ctrl+J, and clears active sessions")
    func secureEventInputPassthroughAndCleanup() {
        let stub = StubConversionProvider()
        stub.stubbedResults["abc"] = ["あ", "abc"]
        var secure = true
        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: buffer.utf16Count,
                    selectedRangeLength: 0,
                    precedingText: buffer.text,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true },
            isSecureInputActive: { secure }
        )

        for ch in "secret" {
            let out = engine.handle(.character(ch, modifiers: []))
            #expect(!out.handled)
            #expect(out.effects.isEmpty)
        }
        #expect(engine.buffer.isEmpty)
        let blockedTrigger = engine.handle(.controlJ)
        #expect(!blockedTrigger.handled)
        #expect(engine.state == .passthrough)

        secure = false
        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        guard case .composing = engine.state else {
            Issue.record("Expected composing state before secure input toggles on")
            return
        }

        secure = true
        let cancelOnSecure = engine.handle(.character("p", modifiers: []))
        #expect(!cancelOnSecure.handled)
        #expect(cancelOnSecure.effects == [
            .setMarkedText(text: "", replacementRange: nil),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
        #expect(engine.buffer.isEmpty)

        // Commit lifecycle event still runs even while secure input is active.
        secure = false
        for ch in "abc" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        secure = true
        let commitDuringSecure = engine.handle(.commitComposition)
        #expect(!commitDuringSecure.handled)
        #expect(commitDuringSecure.effects.contains(.insertText("あ")))
        #expect(engine.state == .passthrough)
    }

    @Test("Uppercase ASCII stays in buffer for backspace rescue and Esc correction")
    func uppercaseBufferRescueAndEscCorrection() {
        let stub = StubConversionProvider()
        stub.stubbedResults["aioe"] = ["あいおえ", "aioe"]
        stub.stubbedResults["aiueO"] = ["あいうえO", "aiueO"]
        stub.stubbedResults["aiueo"] = ["あいうえお", "aiueo"]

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

        for ch in "aioeJ" {
            _ = engine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
            doc.append(ch)
        }
        _ = engine.handle(.backspace)
        doc.removeLast()
        let convertedAioe = engine.handle(.controlJ)
        #expect(convertedAioe.handled)
        #expect(convertedAioe.effects.contains(.setMarkedText(text: "あいおえ", replacementRange: TextReplacementRange(location: 0, length: 4))))
        _ = engine.handle(.returnKey)
        doc = ""

        for ch in "aiueO" {
            _ = engine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
            doc.append(ch)
        }
        _ = engine.handle(.controlJ)
        let esc = engine.handle(.escape)
        #expect(esc.effects.contains(.insertText("aiueO")))
        #expect(engine.buffer.text == "aiueO")

        _ = engine.handle(.backspace)
        doc.removeLast()
        _ = engine.handle(.character("o", modifiers: []))
        doc.append("o")
        let fixed = engine.handle(.controlJ)
        #expect(fixed.handled)
        #expect(fixed.effects.contains(.setMarkedText(text: "あいうえお", replacementRange: TextReplacementRange(location: 0, length: 5))))
    }

    @Test("Registration recursive Ctrl+J keeps uppercase prefixes literal")
    func registrationRecursiveConversionResetsOnUppercase() {
        let stub = StubConversionProvider()
        stub.stubbedResults["tako"] = ["たこ"]
        stub.stubbedHiragana["tako"] = "たこ"
        stub.stubbedResults["sakusei"] = ["作成"]
        stub.stubbedResults["rikuesuto"] = ["リクエスト"]

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { buffer in
                ClientQueryContext(
                    bundleIdentifier: "com.apple.TextEdit",
                    selectedRangeLocation: buffer.utf16Count,
                    selectedRangeLength: 0,
                    precedingText: buffer.text,
                    leftContext: ""
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "tako" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        _ = engine.handle(.controlR)
        for ch in "PRsakusei" {
            _ = engine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
        }
        let sub1 = engine.handle(.controlJ)
        #expect(sub1.effects.contains(.setMarkedText(text: "▼たこ【PR作成】", replacementRange: nil)))
        _ = engine.handle(.returnKey)
        _ = engine.handle(.escape)

        _ = engine.handle(.controlR)
        for ch in "Pull rikuesuto" {
            let event: ImoEvent = ch == " " ? .space(shift: false) : .character(ch, modifiers: ch.isUppercase ? [.shift] : [])
            _ = engine.handle(event)
        }
        let sub2 = engine.handle(.controlJ)
        #expect(sub2.effects.contains(.setMarkedText(text: "▼たこ【Pull リクエスト】", replacementRange: nil)))
    }

    @Test("Deferred terminal AX query trims placeholder-suffixed context, queues fast keys, and cleans up on timeout")
    func deferredTerminalPrecedingTextResolution() {
        let stub = StubConversionProvider()
        stub.stubbedResults["aiue"] = ["あいうえ", "aiue"]
        stub.stubbedHiragana["aiue"] = "あいうえ"

        let engine = InputSessionEngine(
            conversionProvider: stub,
            queryClient: { _ in
                ClientQueryContext(
                    bundleIdentifier: "com.superlogical.rex",
                    selectedRangeLocation: nil,
                    selectedRangeLength: 0,
                    precedingText: nil,
                    leftContext: "",
                    deferTerminalPrecedingTextQuery: true
                )
            },
            isAccessibilityTrusted: { true }
        )

        for ch in "iaiue" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        let trigger = engine.handle(.controlJ)
        #expect(trigger.handled)
        #expect(trigger.effects == [
            .setMarkedText(text: InputSessionEngine.terminalPlaceholderMarkedText, replacementRange: nil),
            .queryTerminalPrecedingText(bundleIdentifier: "com.superlogical.rex", maxUTF16Length: 64),
        ])
        guard case .resolvingTerminalPrecedingText = engine.state else {
            Issue.record("Expected .resolvingTerminalPrecedingText after deferred terminal Ctrl+J")
            return
        }

        let fastKey = engine.handle(.character("x", modifiers: []))
        #expect(fastKey.handled)
        #expect(fastKey.effects.isEmpty)

        let resolved = engine.handle(.terminalPrecedingTextResolved("  aiue\(InputSessionEngine.terminalPlaceholderMarkedText)"))
        #expect(resolved.handled)
        #expect(resolved.effects == [.postTerminalDeletes(count: 5, romaji: "aiue")])

        for _ in 0..<5 {
            _ = engine.handle(.backspace)
        }
        let sentinel = engine.handle(.syntheticSentinel(keyUp: false))
        #expect(sentinel.effects.contains(.setMarkedText(text: "あいうえ", replacementRange: nil)))
        #expect(sentinel.effects.contains(.replayQueuedEvent(.character("x", modifiers: []))))

        _ = engine.handle(.cancelComposition)
        for ch in "iaiue" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let timeout = engine.handle(.terminalDeleteTimeout)
        #expect(!timeout.handled)
        #expect(timeout.effects == [
            .setMarkedText(text: "", replacementRange: nil),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)

        for ch in "iaiue" {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        _ = engine.handle(.controlJ)
        let canceled = engine.handle(.cancelComposition)
        #expect(!canceled.handled)
        #expect(canceled.effects == [
            .setMarkedText(text: "", replacementRange: nil),
            .stopConversion,
            .hideCandidates,
        ])
        #expect(engine.state == .passthrough)
    }
}
