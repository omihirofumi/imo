import Foundation
import ImoCore
import Testing

@MainActor
@Suite("KanaKanjiConversionProvider", .serialized)
struct ConversionIntegrationTests {
    static let provider: KanaKanjiConversionProvider = {
        let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil)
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
}
