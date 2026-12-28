import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

public struct ConversionResultSet: Sendable, Equatable {
    public let candidates: [String]
    public let originalRomaji: String
    public let hiragana: String
    public let katakana: String
    public let usedZenzai: Bool
    public let elapsedMilliseconds: Double

    public init(
        candidates: [String],
        originalRomaji: String,
        hiragana: String,
        katakana: String,
        usedZenzai: Bool,
        elapsedMilliseconds: Double
    ) {
        self.candidates = candidates
        self.originalRomaji = originalRomaji
        self.hiragana = hiragana
        self.katakana = katakana
        self.usedZenzai = usedZenzai
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public protocol ConversionProviding {
    func convert(romaji: String, leftContext: String) -> ConversionResultSet
    func commit(selectedIndex: Int)
    func stopComposition()
}

public final class KanaKanjiConversionProvider: ConversionProviding {
    public static let defaultModelFilename = "zenz-v3.1-small.gguf"
    private static let defaultDictionaryBundleName = "AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary.bundle"

    private let converter: KanaKanjiConverter
    private let modelURL: URL?
    private let learningDirectoryURL: URL?
    private let sharedContainerURL: URL
    private let textReplacer: TextReplacer
    public let usesBundledDictionary: Bool
    private var lastCandidateObjects: [Candidate?] = []

    public init(
        modelURL: URL? = KanaKanjiConversionProvider.defaultZenzaiModelURL(),
        learningDirectoryURL: URL? = KanaKanjiConversionProvider.defaultLearningDirectoryURL(),
        preloadDictionary: Bool = true
    ) {
        if let bundled = Self.resolveBundledDictionaryURLs() {
            self.converter = KanaKanjiConverter(dictionaryURL: bundled.dictionaryURL, preloadDictionary: preloadDictionary)
            if let emojiURL = bundled.emojiURL {
                self.textReplacer = TextReplacer { emojiURL }
            } else {
                self.textReplacer = .empty
            }
            self.usesBundledDictionary = true
        } else {
            self.converter = KanaKanjiConverter.withDefaultDictionary(preloadDictionary: preloadDictionary)
            self.textReplacer = .withDefaultEmojiDictionary()
            self.usesBundledDictionary = false
        }
        if let modelURL, Self.isValidGGUFFile(at: modelURL) {
            self.modelURL = modelURL
        } else {
            self.modelURL = nil
        }
        self.learningDirectoryURL = learningDirectoryURL
        if let learningDirectoryURL {
            try? FileManager.default.createDirectory(at: learningDirectoryURL, withIntermediateDirectories: true)
            self.sharedContainerURL = learningDirectoryURL
        } else {
            self.sharedContainerURL = FileManager.default.temporaryDirectory
        }
    }

    private static func resolveBundledDictionaryURLs() -> (dictionaryURL: URL, emojiURL: URL?)? {
        var resourceDirs: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            resourceDirs.append(resourceURL)
        }
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            resourceDirs.append(execDir.appendingPathComponent("../Imo.app/Contents/Resources", isDirectory: true).standardizedFileURL)
            resourceDirs.append(execDir.appendingPathComponent("../Applications/Imo.app/Contents/Resources", isDirectory: true).standardizedFileURL)
            resourceDirs.append(execDir.appendingPathComponent("../share/imo/bundle/Contents/Resources", isDirectory: true).standardizedFileURL)
        }
        var candidateRoots: [URL] = []
        for resourceURL in resourceDirs {
            let bundleURL = resourceURL.appendingPathComponent(defaultDictionaryBundleName, isDirectory: true)
            candidateRoots.append(bundleURL)
            candidateRoots.append(bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true))
        }
        for root in candidateRoots {
            let dictionaryURL = root.appendingPathComponent("Dictionary", isDirectory: true)
            if FileManager.default.fileExists(atPath: dictionaryURL.path) {
                let emojiDir = root.appendingPathComponent("EmojiDictionary", isDirectory: true)
                let emojiCandidates = [
                    "emoji_all_E16.0.txt",
                    "emoji_all_E15.1.txt",
                    "emoji_all_E15.0.txt",
                ]
                let emojiURL = emojiCandidates
                    .map { emojiDir.appendingPathComponent($0, isDirectory: false) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
                return (dictionaryURL, emojiURL)
            }
        }
        return nil
    }

    public var isZenzaiEnabled: Bool {
        modelURL != nil
    }

    public var zenzaiModelURL: URL? {
        modelURL
    }

    public var zenzStatus: String {
        converter.zenzStatus
    }

    public static func defaultApplicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Imo", isDirectory: true)
    }

    public static func defaultLearningDirectoryURL() -> URL {
        defaultApplicationSupportDirectory().appendingPathComponent("Learning", isDirectory: true)
    }

    public static func defaultZenzaiModelURL() -> URL? {
        if let envPath = ProcessInfo.processInfo.environment["IMO_ZENZAI_MODEL_PATH"], !envPath.isEmpty {
            let envURL = URL(fileURLWithPath: envPath)
            if isValidGGUFFile(at: envURL) {
                return envURL
            }
        }

        let supportURL = defaultApplicationSupportDirectory()
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(defaultModelFilename, isDirectory: false)
        if isValidGGUFFile(at: supportURL) {
            return supportURL
        }

        if let bundledURL = Bundle.main.url(forResource: "zenz-v3.1-small", withExtension: "gguf"),
           isValidGGUFFile(at: bundledURL) {
            return bundledURL
        }

        return nil
    }

    public static func isValidGGUFFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else {
            return false
        }
        return header.elementsEqual([0x47, 0x47, 0x55, 0x46])
    }

    public func warmUp() {
        _ = convert(romaji: "a", leftContext: "")
        stopComposition()
    }

    public func convert(romaji: String, leftContext: String = "") -> ConversionResultSet {
        let start = CFAbsoluteTimeGetCurrent()
        guard !romaji.isEmpty else {
            return ConversionResultSet(
                candidates: [],
                originalRomaji: romaji,
                hiragana: "",
                katakana: "",
                usedZenzai: false,
                elapsedMilliseconds: 0
            )
        }

        converter.stopComposition()

        var composingText = ComposingText()
        var elements: [ComposingText.InputElement] = []
        elements.reserveCapacity(romaji.count + 1)
        for ch in romaji {
            switch ch {
            case "-":
                elements.append(.init(piece: .character("ー"), inputStyle: .direct))
            case ",":
                elements.append(.init(piece: .character("、"), inputStyle: .direct))
            case ".":
                elements.append(.init(piece: .character("。"), inputStyle: .direct))
            case "?":
                elements.append(.init(piece: .character("？"), inputStyle: .direct))
            case "!":
                elements.append(.init(piece: .character("！"), inputStyle: .direct))
            case "'":
                elements.append(.init(piece: .compositionSeparator, inputStyle: .roman2kana))
            default:
                elements.append(.init(piece: .character(ch), inputStyle: .roman2kana))
            }
        }
        // Appending compositionSeparator flushes trailing single "n" via roman2kana's built-in rule without doubling "nn".
        elements.append(.init(piece: .compositionSeparator, inputStyle: .roman2kana))
        composingText.insertAtCursorPosition(elements)

        let hiragana = composingText.convertTarget
        let katakana = Self.hiraganaToKatakana(hiragana)

        let hasAlphanumeric = romaji.unicodeScalars.contains { scalar in
            (0x61...0x7A).contains(scalar.value) || (0x30...0x39).contains(scalar.value)
        }
        if !hasAlphanumeric {
            // Skip Zenzai inference on pure punctuation so output stays deterministic and low-latency.
            let candidates = Self.punctuationOnlyCandidates(for: romaji, mappedJapanese: hiragana)
            lastCandidateObjects = Array(repeating: nil, count: candidates.count)
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return ConversionResultSet(
                candidates: candidates,
                originalRomaji: romaji,
                hiragana: hiragana,
                katakana: katakana,
                usedZenzai: false,
                elapsedMilliseconds: elapsed
            )
        }

        let memoryDir = learningDirectoryURL ?? sharedContainerURL
        let zenzaiMode: ConvertRequestOptions.ZenzaiMode
        if let modelURL {
            let trimmedContext = String(leftContext.suffix(40))
            zenzaiMode = .on(
                weight: modelURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(.init(
                    leftSideContext: trimmedContext.isEmpty ? nil : trimmedContext,
                    maxLeftSideContextLength: 40
                ))
            )
        } else {
            zenzaiMode = .off
        }

        // Disabling prediction prevents suffix completions from outranking exact post-converted phrases.
        let options = ConvertRequestOptions(
            N_best: 10,
            needTypoCorrection: false,
            requireJapanesePrediction: false,
            requireEnglishPrediction: false,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: false,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: learningDirectoryURL != nil ? .inputAndOutput : .nothing,
            memoryDirectoryURL: memoryDir,
            sharedContainerURL: sharedContainerURL,
            textReplacer: textReplacer,
            specialCandidateProviders: KanaKanjiConverter.defaultSpecialCandidateProviders,
            zenzaiMode: zenzaiMode,
            preloadDictionary: true,
            metadata: .init(versionString: "Imo Version 0.1.3")
        )

        let result = converter.requestCandidates(composingText, options: options)
        let targetRubyCount = katakana.count

        var seen = Set<String>()
        var orderedTexts: [String] = []
        var orderedObjects: [Candidate?] = []

        func appendCandidate(_ text: String, object: Candidate?) {
            guard !text.isEmpty, seen.insert(text).inserted else { return }
            orderedTexts.append(text)
            orderedObjects.append(object)
        }

        let fullMatchCandidates = result.mainResults.filter { candidate in
            let rubyLength = candidate.data.reduce(0) { $0 + $1.ruby.count }
            return rubyLength == targetRubyCount || candidate.rubyCount == targetRubyCount
        }

        if !fullMatchCandidates.isEmpty {
            for candidate in fullMatchCandidates {
                appendCandidate(candidate.text, object: candidate)
            }
        } else if let maxRuby = result.mainResults.map(\.rubyCount).max(), maxRuby > 0 {
            for candidate in result.mainResults where candidate.rubyCount == maxRuby {
                appendCandidate(candidate.text, object: candidate)
            }
        }

        appendCandidate(hiragana, object: nil)
        appendCandidate(katakana, object: nil)
        appendCandidate(romaji, object: nil)

        lastCandidateObjects = orderedObjects

        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return ConversionResultSet(
            candidates: orderedTexts,
            originalRomaji: romaji,
            hiragana: hiragana,
            katakana: katakana,
            usedZenzai: modelURL != nil,
            elapsedMilliseconds: elapsed
        )
    }

    public func commit(selectedIndex: Int) {
        guard learningDirectoryURL != nil,
              selectedIndex >= 0,
              selectedIndex < lastCandidateObjects.count,
              let candidate = lastCandidateObjects[selectedIndex]
        else {
            return
        }
        converter.setCompletedData(candidate)
        converter.updateLearningData(candidate)
        converter.commitUpdateLearningData()
    }

    public func stopComposition() {
        lastCandidateObjects.removeAll(keepingCapacity: true)
        converter.stopComposition()
    }

    public static func hiraganaToKatakana(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
    }

    private static func punctuationOnlyCandidates(for romaji: String, mappedJapanese: String) -> [String] {
        let raw: [String]
        switch romaji {
        case ".":
            raw = ["。", "．", "・", "."]
        case ",":
            raw = ["、", "，", ","]
        case "?":
            raw = ["？", "?"]
        case "!":
            raw = ["！", "!"]
        case "...":
            raw = ["…", "。。。", "..."]
        default:
            raw = [mappedJapanese, romaji]
        }
        var seen = Set<String>()
        return raw.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
