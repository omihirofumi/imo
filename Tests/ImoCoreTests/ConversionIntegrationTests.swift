import Foundation
import ImoCore
import Testing

@MainActor
@Suite("KanaKanjiConversionProvider", .serialized)
struct ConversionIntegrationTests {
    static let provider: KanaKanjiConversionProvider = {
        let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil, userDictionaryURL: nil)
        provider.warmUp()
        return provider
    }()

    @Test("Converts core post-conversion phrases accurately")
    func convertsCorePhrases() {
        let shiteoite = Self.provider.convert(romaji: "shiteoite")
        #expect(shiteoite.candidates.first == "しておいて")

        let henkanSingleN = Self.provider.convert(romaji: "henkan")
        let henkanDoubleN = Self.provider.convert(romaji: "henkann")
        #expect(henkanSingleN.candidates.contains("変換"))
        #expect(henkanDoubleN.candidates.contains("変換"))
        #expect(henkanSingleN.hiragana == "へんかん")
        #expect(henkanDoubleN.hiragana == "へんかん")

        let nihon = Self.provider.convert(romaji: "nihon")
        #expect(nihon.candidates.first == "日本")

        let modeless = Self.provider.convert(romaji: "mo-doresu")
        #expect(modeless.candidates.contains("モードレス"))

        let shinya = Self.provider.convert(romaji: "shin'ya")
        #expect(shinya.candidates.contains("深夜"))

        let konnichiha = Self.provider.convert(romaji: "konnichiha")
        let konnnichiha = Self.provider.convert(romaji: "konnnichiha")
        #expect(konnnichiha.hiragana == "こんにちは")
        #expect(konnichiha.hiragana == "こんいちは")
        #expect(konnnichiha.candidates.contains("こんにちは"))

        let punctuated = Self.provider.convert(romaji: "koreha,tesutodesu.")
        #expect(punctuated.hiragana == "これは、てすとです。")
        #expect(punctuated.candidates.first?.contains("テスト") == true)
    }

    @Test("Always includes hiragana, katakana, and original romaji fallbacks")
    func includesFallbackCandidates() {
        let result = Self.provider.convert(romaji: "henkan")
        #expect(result.candidates.contains("へんかん"))
        #expect(result.candidates.contains("ヘンカン"))
        #expect(result.candidates.contains("henkan"))
    }

    @Test("Converts multi-clause sentence cleanly and reports latency")
    func convertsMultiClauseSentence() {
        let sentence = Self.provider.convert(romaji: "watashihagenkidesu")
        print("BENCH watashihagenkidesu => \(sentence.candidates.first ?? "") (zenzai=\(sentence.usedZenzai), elapsed_ms=\(String(format: "%.1f", sentence.elapsedMilliseconds)))")
        #expect(sentence.candidates.first != nil)
        #expect(sentence.candidates.first?.contains("元気") == true)

        let longer = Self.provider.convert(romaji: "korehatotemobenrinanihongonohenkandesu")
        print("BENCH korehatotemobenrinanihongonohenkandesu => \(longer.candidates.first ?? "") (zenzai=\(longer.usedZenzai), elapsed_ms=\(String(format: "%.1f", longer.elapsedMilliseconds)))")
        #expect(longer.candidates.first?.contains("便利") == true)
        #expect(longer.candidates.first?.contains("変換") == true)
    }

    @Test("Converts standalone punctuation deterministically without Zenzai")
    func convertsStandalonePunctuationDeterministically() {
        let period = Self.provider.convert(romaji: ".")
        #expect(period.candidates == ["。", "．", "・", "."])
        #expect(!period.usedZenzai)

        let comma = Self.provider.convert(romaji: ",")
        #expect(comma.candidates.first == "、")
        #expect(!comma.usedZenzai)

        let question = Self.provider.convert(romaji: "?")
        #expect(question.candidates.first == "？")
        #expect(!question.usedZenzai)

        let exclamation = Self.provider.convert(romaji: "!")
        #expect(exclamation.candidates.first == "！")
        #expect(!exclamation.usedZenzai)

        let ellipsis = Self.provider.convert(romaji: "...")
        #expect(ellipsis.candidates.first == "…")
        #expect(!ellipsis.usedZenzai)
    }

    @Test("Applies user dictionary entries with exact priority, LOUDS multi-clause segmentation, and live reload")
    func appliesUserDictionaryAndLiveReload() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("imo-conversion-dict-test-\(UUID().uuidString).tsv", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = UserDictionaryStore(fileURL: tempURL)
        try store.add(try UserDictionaryEntry(reading: "いも", word: "Imo", partOfSpeech: .properNoun))
        try store.add(try UserDictionaryEntry(reading: "ぷるりくえすと", word: "PullRequest", partOfSpeech: .properNoun))
        try store.add(try UserDictionaryEntry(reading: "k8s", word: "Kubernetes", partOfSpeech: .properNoun))

        let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil, userDictionaryURL: tempURL)
        #expect(provider.convert(romaji: "imo").candidates.first == "Imo")
        #expect(provider.convert(romaji: "imouto").candidates.first == "妹")
        #expect(provider.convert(romaji: "pururikuesutodesu").candidates.first == "PullRequestです")
        #expect(provider.convert(romaji: "k8s").candidates.first == "Kubernetes")

        try store.add(try UserDictionaryEntry(reading: "ぷるりく", word: "Pull Request"))
        #expect(provider.convert(romaji: "pururiku").candidates.first == "Pull Request")

        try store.remove(reading: "imo")
        #expect(provider.convert(romaji: "imo").candidates.first != "Imo")
    }

    @Test("Rescues unconverted leading ASCII prefixes and slices romaji by kana boundaries")
    func rescuesASCIIPrefixesAndSlicesRomaji() {
        let sshKey = Self.provider.convert(romaji: "sshki-")
        #expect(sshKey.candidates.first == "sshキー")

        let http = Self.provider.convert(romaji: "httpni")
        #expect(http.candidates.first == "httpに")

        let v2 = Self.provider.convert(romaji: "v2ni")
        #expect(v2.candidates.first == "v2に")

        let counter = Self.provider.convert(romaji: "3tsu")
        #expect(counter.candidates.first == "3つ" || counter.candidates.first == "三つ")

        let slices = KanaKanjiConversionProvider.romajiSubstringsForKanaRanges(
            romaji: "kyouhameritto",
            kanaLengths: [4, 4]
        )
        #expect(slices == ["kyouha", "meritto"])

        #expect(KanaKanjiConversionProvider.toFullWidthRoman("abc-1") == "ａｂｃ−１" || KanaKanjiConversionProvider.toFullWidthRoman("abc-1") == "ａｂｃ－１")
        #expect(KanaKanjiConversionProvider.toHalfWidthKatakana("めりっと") == "ﾒﾘｯﾄ")
        #expect(KanaKanjiConversionProvider.capitalizedASCII("meritto") == "Meritto")
    }

    @Test("Preserves uppercase ASCII literally and maps romaji slices across auto-flushed separators")
    func preservesUppercaseASCIIAndMapsSlices() {
        let prwo = Self.provider.convert(romaji: "PRwo")
        #expect(prwo.candidates.first == "PRを")

        let mid = Self.provider.convert(romaji: "korehaPRdesu")
        #expect(mid.candidates.first == "これはPRです")

        let nihonPR = Self.provider.convert(romaji: "nihonPR")
        #expect(nihonPR.hiragana == "にほんPR")
        if Self.provider.isZenzaiEnabled {
            #expect(nihonPR.candidates.first == "日本PR")
        } else {
            #expect(nihonPR.candidates.contains("日本PR"))
        }

        let s3 = Self.provider.convert(romaji: "S3ni")
        #expect(s3.candidates.first == "S3に")

        let aiueO = Self.provider.convert(romaji: "aiueO")
        #expect(aiueO.candidates.contains("あいうえO"))

        let nihonPeriod = Self.provider.convert(romaji: "nihon.")
        #expect(nihonPeriod.hiragana == "にほん。")

        let nihonPRSlices = KanaKanjiConversionProvider.romajiSubstringsForKanaRanges(
            romaji: "nihonPR",
            kanaLengths: [3, 2]
        )
        #expect(nihonPRSlices == ["nihon", "PR"])

        let midSlices = KanaKanjiConversionProvider.romajiSubstringsForKanaRanges(
            romaji: "korehaPRdesu",
            kanaLengths: [3, 2, 2]
        )
        #expect(midSlices == ["koreha", "PR", "desu"])
    }
}
