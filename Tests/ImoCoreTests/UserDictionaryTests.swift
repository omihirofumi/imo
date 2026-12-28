import Darwin
import Foundation
import ImoCore
import Testing

@Suite("UserDictionary")
struct UserDictionaryTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("imo-user-dict-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Resolves default dictionary path from env, XDG_CONFIG_HOME, and home fallback")
    func resolvesDefaultFileURL() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        let explicit = UserDictionaryStore.defaultFileURL(
            environment: ["IMO_USER_DICTIONARY_PATH": "/custom/path/dict.tsv"],
            homeDirectoryURL: home
        )
        #expect(explicit.path == "/custom/path/dict.tsv")

        let explicitTilde = UserDictionaryStore.defaultFileURL(
            environment: ["IMO_USER_DICTIONARY_PATH": "~/dotfiles/imo.tsv"],
            homeDirectoryURL: home
        )
        #expect(explicitTilde.path == "/Users/example/dotfiles/imo.tsv")

        let xdgAbsolute = UserDictionaryStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg"],
            homeDirectoryURL: home
        )
        #expect(xdgAbsolute.path == "/tmp/xdg/imo/dictionary.tsv")

        let xdgRelativeIgnored = UserDictionaryStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "relative/config"],
            homeDirectoryURL: home
        )
        #expect(xdgRelativeIgnored.path == "/Users/example/.config/imo/dictionary.tsv")

        let fallback = UserDictionaryStore.defaultFileURL(
            environment: [:],
            homeDirectoryURL: home
        )
        #expect(fallback.path == "/Users/example/.config/imo/dictionary.tsv")
    }

    @Test("Normalizes readings consistently across hiragana, katakana, romaji, and abbreviations")
    func normalizesReadings() throws {
        #expect(try UserDictionaryStore.normalizeReading("たんご") == "たんご")
        #expect(try UserDictionaryStore.normalizeReading("タンゴ") == "たんご")
        #expect(try UserDictionaryStore.normalizeReading("モードレス") == "もーどれす")
        #expect(try UserDictionaryStore.normalizeReading("mo-doresu") == "もーどれす")
        #expect(try UserDictionaryStore.normalizeReading("tango") == "たんご")
        #expect(try UserDictionaryStore.normalizeReading("shin'ya") == "しんや")
        #expect(try UserDictionaryStore.normalizeReading("ghq") == "ghq")
        #expect(try UserDictionaryStore.normalizeReading("k8s") == "k8s")
        #expect(try UserDictionaryStore.normalizeReading("  たんご  ") == "たんご")

        #expect(throws: UserDictionaryError.emptyReading) {
            _ = try UserDictionaryStore.normalizeReading("   ")
        }
        #expect(throws: UserDictionaryError.invalidReading("a\tb")) {
            _ = try UserDictionaryStore.normalizeReading("a\tb")
        }
        #expect(throws: UserDictionaryError.invalidReading("a\nb")) {
            _ = try UserDictionaryStore.normalizeReading("a\nb")
        }
        #expect(throws: UserDictionaryError.invalidReading("たん ご")) {
            _ = try UserDictionaryStore.normalizeReading("たん ご")
        }

        #expect(throws: UserDictionaryError.emptyWord) {
            _ = try UserDictionaryEntry(reading: "いも", word: "")
        }
        #expect(throws: UserDictionaryError.invalidWord("a\tb")) {
            _ = try UserDictionaryEntry(reading: "いも", word: "a\tb")
        }
        let spacedWord = try UserDictionaryEntry(reading: "ぷるりく", word: "Pull Request")
        #expect(spacedWord.word == "Pull Request")
    }

    @Test("Parses 2-column and 3-column TSV, POS aliases, preserves leading comments, and reports warnings")
    func parsesTSVAndPreservesComments() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("dictionary.tsv", isDirectory: false)
        let raw = """
        # Imo user dictionary
        # Format: reading<TAB>word[<TAB>pos]

        いも\tImo
        たんご\t単語\tnoun
        bad_line_without_tab
        badpos\t語\tunknown_pos
        あとおき\t後置\t一般名詞
        """
        try raw.write(to: fileURL, atomically: true, encoding: .utf8)

        let store = UserDictionaryStore(fileURL: fileURL)
        let snapshot = store.load()
        #expect(snapshot.entries == [
            try UserDictionaryEntry(reading: "いも", word: "Imo", partOfSpeech: .properNoun),
            try UserDictionaryEntry(reading: "たんご", word: "単語", partOfSpeech: .commonNoun),
            try UserDictionaryEntry(reading: "あとおき", word: "後置", partOfSpeech: .commonNoun),
        ])
        #expect(snapshot.warnings.count == 2)
        #expect(snapshot.warnings[0].lineNumber == 6)
        #expect(snapshot.warnings[1].lineNumber == 7)

        try store.save(snapshot.entries)
        let rewritten = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(rewritten == """
        # Imo user dictionary
        # Format: reading<TAB>word[<TAB>pos]
        いも\tImo
        たんご\t単語\t一般名詞
        あとおき\t後置\t一般名詞

        """)
    }

    @Test("Supports add, idempotent duplicate, POS update, and remove operations")
    func addAndRemoveLifecycle() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = UserDictionaryStore(fileURL: dir.appendingPathComponent("dictionary.tsv"))
        let first = try UserDictionaryEntry(reading: "たんご", word: "単語", partOfSpeech: .properNoun)
        #expect(try store.add(first) == true)
        #expect(try store.add(first) == false)

        let updatedPOS = try UserDictionaryEntry(reading: "たんご", word: "単語", partOfSpeech: .commonNoun)
        #expect(try store.add(updatedPOS) == true)
        #expect(store.load().entries == [updatedPOS])

        let second = try UserDictionaryEntry(reading: "tango", word: "Tango", partOfSpeech: .properNoun)
        #expect(try store.add(second) == true)
        #expect(store.load().entries.count == 2)

        let removedSpecific = try store.remove(reading: "たんご", word: "Tango")
        #expect(removedSpecific == [second])
        #expect(store.load().entries == [updatedPOS])

        #expect(throws: UserDictionaryError.entryNotFound(reading: "たんご", word: "missing")) {
            _ = try store.remove(reading: "たんご", word: "missing")
        }

        let removedByReading = try store.remove(reading: "tango")
        #expect(removedByReading == [updatedPOS])
        #expect(store.load().entries.isEmpty)
    }

    @Test("Respects symlinks when writable and rejects read-only symlink targets without clobbering")
    func handlesSymlinkTargetsSafely() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("target.tsv", isDirectory: false)
        let linkURL = dir.appendingPathComponent("dictionary.tsv", isDirectory: false)
        try "いも\tImo\n".write(to: targetURL, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let store = UserDictionaryStore(fileURL: linkURL)
        try store.add(try UserDictionaryEntry(reading: "けんさく", word: "検索"))

        var lst = stat()
        #expect(Darwin.lstat(linkURL.path, &lst) == 0)
        #expect((lst.st_mode & S_IFMT) == S_IFLNK)
        let targetContent = try String(contentsOf: targetURL, encoding: .utf8)
        #expect(targetContent.contains("けんさく\t検索"))

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: targetURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetURL.path) }

        do {
            try store.add(try UserDictionaryEntry(reading: "てすと", word: "TEST"))
            Issue.record("Expected readOnlyDestination error for read-only symlink target")
        } catch let error as UserDictionaryError {
            #expect(error == .readOnlyDestination(targetURL.resolvingSymlinksInPath().path))
        }

        var lstAfter = stat()
        #expect(Darwin.lstat(linkURL.path, &lstAfter) == 0)
        #expect((lstAfter.st_mode & S_IFMT) == S_IFLNK)
    }
}
