import ImoCore
import Testing

@Suite("RomajiBuffer")
struct RomajiBufferTests {
    @Test("Records lowercase ASCII letters and digits")
    func recordsLettersAndDigits() {
        var buffer = RomajiBuffer()
        buffer.recordString("git")
        #expect(buffer.text == "git")
        buffer.record(character: " ")
        #expect(buffer.isEmpty)
        buffer.recordString("push")
        buffer.record(character: " ")
        buffer.recordString("3tsu")
        #expect(buffer.text == "3tsu")
    }

    @Test("Records standalone punctuation while keeping leading hyphen excluded")
    func handlesIntraPhraseSymbols() {
        var buffer = RomajiBuffer()
        buffer.record(character: "-")
        #expect(buffer.isEmpty)

        buffer.recordString("mo-doresu")
        #expect(buffer.text == "mo-doresu")

        buffer.record(character: ",")
        buffer.recordString("kore.")
        #expect(buffer.text == "mo-doresu,kore.")

        for (symbol, expected) in [(".", "."), (",", ","), ("?", "?"), ("!", "!")] {
            buffer.reset()
            buffer.recordString(symbol)
            #expect(buffer.text == expected)
        }

        buffer.reset()
        buffer.recordString("./nihongo")
        #expect(buffer.text == "nihongo")
    }

    @Test("Handles apostrophe only immediately after n for disambiguation")
    func handlesApostropheDisambiguation() {
        var buffer = RomajiBuffer()
        buffer.recordString("'konnichiha")
        #expect(buffer.text == "konnichiha")

        buffer.reset()
        buffer.recordString("shin'ya")
        #expect(buffer.text == "shin'ya")

        buffer.reset()
        buffer.recordString("tan'i")
        #expect(buffer.text == "tan'i")

        buffer.reset()
        buffer.recordString("don't")
        #expect(buffer.text == "don't")

        buffer.reset()
        buffer.recordString("it's")
        #expect(buffer.text == "s")
    }

    @Test("Records uppercase ASCII and keeps apostrophe limited to lowercase n")
    func recordsUppercaseASCII() {
        var buffer = RomajiBuffer()
        buffer.recordString("aioeJ")
        #expect(buffer.text == "aioeJ")
        buffer.deleteLast()
        #expect(buffer.text == "aioe")

        buffer.reset()
        buffer.recordString("PRwo")
        #expect(buffer.text == "PRwo")

        buffer.reset()
        buffer.recordString("N'a")
        #expect(buffer.text == "a")
    }

    @Test("Deletes last character and enforces max capacity")
    func deleteAndCapacity() {
        var buffer = RomajiBuffer(maxCapacity: 5)
        buffer.recordString("abcdefg")
        #expect(buffer.text == "cdefg")
        buffer.deleteLast()
        #expect(buffer.text == "cdef")
        buffer.reset()
        buffer.deleteLast()
        #expect(buffer.isEmpty)
    }
}

@Suite("ClientStrategy")
struct ClientStrategyTests {
    @Test("Always selects terminalBackspace for known terminals")
    func knownTerminalsUseBackspace() {
        var buffer = RomajiBuffer()
        buffer.recordString("shiteoite")

        for bundleID in ["com.superlogical.rex", "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2"] {
            let strategy = ClientStrategy.decide(
                bundleIdentifier: bundleID,
                selectedRangeLocation: 20,
                selectedRangeLength: 0,
                precedingText: "git push shiteoite",
                buffer: buffer
            )
            #expect(strategy == .terminalBackspace(deleteCount: 9, romaji: "shiteoite"))
        }
    }

    @Test("Trims terminal delete range to longest suffix matching AX preceding text and falls back on mismatch")
    func knownTerminalsTrimSuffixWithPrecedingText() {
        var buffer = RomajiBuffer()
        buffer.recordString("iaieo")

        let rexTrimmed = ClientStrategy.decide(
            bundleIdentifier: "com.superlogical.rex",
            selectedRangeLocation: nil,
            selectedRangeLength: 0,
            precedingText: "    aieo",
            buffer: buffer
        )
        #expect(rexTrimmed == .terminalBackspace(deleteCount: 4, romaji: "aieo"))

        buffer.reset()
        buffer.recordString("jjliaieo")
        let ghosttyTrimmed = ClientStrategy.decide(
            bundleIdentifier: "com.mitchellh.ghostty",
            selectedRangeLocation: nil,
            selectedRangeLength: 0,
            precedingText: "    aieo",
            buffer: buffer
        )
        #expect(ghosttyTrimmed == .terminalBackspace(deleteCount: 4, romaji: "aieo"))

        buffer.reset()
        buffer.recordString("aieo")
        let fallback = ClientStrategy.decide(
            bundleIdentifier: "com.superlogical.rex",
            selectedRangeLocation: nil,
            selectedRangeLength: 0,
            precedingText: "unrelated TUI status",
            buffer: buffer
        )
        #expect(fallback == .terminalBackspace(deleteCount: 4, romaji: "aieo"))
    }

    @Test("Uses native replacementRange when preceding text matches full buffer")
    func nativeReplacementMatchesFullBuffer() {
        var buffer = RomajiBuffer()
        buffer.recordString("shiteoite")

        let strategy = ClientStrategy.decide(
            bundleIdentifier: "com.apple.TextEdit",
            selectedRangeLocation: 18,
            selectedRangeLength: 0,
            precedingText: "git push shiteoite",
            buffer: buffer
        )
        #expect(strategy == .nativeReplacement(
            range: TextReplacementRange(location: 9, length: 9),
            matchedRomaji: "shiteoite"
        ))
    }

    @Test("Uses longest matching suffix when editor dropped earlier text")
    func nativeReplacementMatchesSuffix() {
        var buffer = RomajiBuffer()
        buffer.recordString("shiteoite")

        let strategy = ClientStrategy.decide(
            bundleIdentifier: "com.apple.TextEdit",
            selectedRangeLocation: 8,
            selectedRangeLength: 0,
            precedingText: "foo oite",
            buffer: buffer
        )
        #expect(strategy == .nativeReplacement(
            range: TextReplacementRange(location: 4, length: 4),
            matchedRomaji: "oite"
        ))
    }

    @Test("Aborts safely when document text diverges from buffer")
    func abortsOnStaleBuffer() {
        var buffer = RomajiBuffer()
        buffer.recordString("shiteoite")

        let strategy = ClientStrategy.decide(
            bundleIdentifier: "com.apple.TextEdit",
            selectedRangeLocation: 10,
            selectedRangeLength: 0,
            precedingText: "other text",
            buffer: buffer
        )
        #expect(strategy == .abortStaleBuffer)
    }

    @Test("Falls back to terminalBackspace when client lacks TSMDocumentAccess")
    func fallsBackWithoutTSM() {
        var buffer = RomajiBuffer()
        buffer.recordString("henkan")

        let strategy = ClientStrategy.decide(
            bundleIdentifier: "com.example.CustomEditor",
            selectedRangeLocation: nil,
            selectedRangeLength: 0,
            precedingText: nil,
            buffer: buffer
        )
        #expect(strategy == .terminalBackspace(deleteCount: 6, romaji: "henkan"))
    }
}
