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
    func convertKana(_ hiragana: String, rawRomaji: String, leftContext: String) -> ConversionResultSet
    func commit(selectedIndex: Int)
    func stopComposition()
}

public extension ConversionProviding {
    func convertKana(_ hiragana: String, rawRomaji: String, leftContext: String) -> ConversionResultSet {
        convert(romaji: hiragana, leftContext: leftContext)
    }
}

public final class KanaKanjiConversionProvider: ConversionProviding {
    public static let versionString = "Imo Version 0.3.1"
    public static let defaultModelFilename = "zenz-v3.1-small.gguf"
    private static let defaultDictionaryBundleName = "AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary.bundle"

    private let converter: KanaKanjiConverter
    private let modelURL: URL?
    private let learningDirectoryURL: URL?
    private let learningFallbackContainerURL: URL
    private let userDictionaryStore: UserDictionaryStore?
    private let userDictionaryCacheRootURL: URL
    private var activeUserDictionaryContainerURL: URL
    private var userDictionaryRevision: UInt64 = 0
    private var lastUserDictionaryFingerprint: UserDictionaryFileFingerprint?
    private var exactUserWordsByRuby: [String: [String]] = [:]
    private let charIDMap: [Character: UInt8]?
    private let textReplacer: TextReplacer
    public let usesBundledDictionary: Bool
    private var lastCandidateObjects: [Candidate?] = []

    public init(
        modelURL: URL? = KanaKanjiConversionProvider.defaultZenzaiModelURL(),
        learningDirectoryURL: URL? = KanaKanjiConversionProvider.defaultLearningDirectoryURL(),
        userDictionaryURL: URL? = UserDictionaryStore.defaultFileURL(),
        preloadDictionary: Bool = true
    ) {
        let bundled = Self.resolveBundledDictionaryURLs()
        if let bundled {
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
        // Resolve after converter initialization so Bundle.module is already present in Bundle.allBundles under swift test.
        let resolvedDictionaryURL = bundled?.dictionaryURL ?? Self.resolveBundledDictionaryURLs()?.dictionaryURL
        if let charIDURL = resolvedDictionaryURL?.appendingPathComponent("louds/charID.chid", isDirectory: false),
           let charIDString = try? String(contentsOf: charIDURL, encoding: .utf8)
        {
            self.charIDMap = Dictionary(uniqueKeysWithValues: charIDString.enumerated().map { ($0.element, UInt8($0.offset)) })
        } else {
            self.charIDMap = nil
        }
        if let modelURL, Self.isValidGGUFFile(at: modelURL) {
            self.modelURL = modelURL
        } else {
            self.modelURL = nil
        }
        self.learningDirectoryURL = learningDirectoryURL
        if let learningDirectoryURL {
            try? FileManager.default.createDirectory(at: learningDirectoryURL, withIntermediateDirectories: true)
            self.learningFallbackContainerURL = learningDirectoryURL
        } else {
            self.learningFallbackContainerURL = FileManager.default.temporaryDirectory
        }
        self.userDictionaryCacheRootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImoUserDict-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        self.userDictionaryStore = userDictionaryURL.map { UserDictionaryStore(fileURL: $0) }
        self.activeUserDictionaryContainerURL = self.learningFallbackContainerURL
        if self.userDictionaryStore != nil {
            self.reloadUserDictionaryIfNeeded()
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: userDictionaryCacheRootURL)
    }

    private static func resolveBundledDictionaryURLs() -> (dictionaryURL: URL, emojiURL: URL?)? {
        var resourceDirs: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            resourceDirs.append(resourceURL)
        }
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            resourceDirs.append(execDir)
            resourceDirs.append(execDir.appendingPathComponent("../../..", isDirectory: true).standardizedFileURL)
            resourceDirs.append(execDir.appendingPathComponent("../Imo.app/Contents/Resources", isDirectory: true).standardizedFileURL)
            resourceDirs.append(execDir.appendingPathComponent("../Applications/Imo.app/Contents/Resources", isDirectory: true).standardizedFileURL)
            resourceDirs.append(execDir.appendingPathComponent("../share/imo/bundle/Contents/Resources", isDirectory: true).standardizedFileURL)
        }
        for bundle in Bundle.allBundles {
            resourceDirs.append(bundle.bundleURL)
            if let resourceURL = bundle.resourceURL {
                resourceDirs.append(resourceURL)
            }
            resourceDirs.append(bundle.bundleURL.deletingLastPathComponent())
            if let execDir = bundle.executableURL?.deletingLastPathComponent() {
                resourceDirs.append(execDir)
                resourceDirs.append(execDir.appendingPathComponent("../../..", isDirectory: true).standardizedFileURL)
            }
        }
        var seenDirs = Set<String>()
        var candidateRoots: [URL] = []
        for resourceURL in resourceDirs {
            guard seenDirs.insert(resourceURL.path).inserted else { continue }
            candidateRoots.append(resourceURL)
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

    public func reloadUserDictionaryIfNeeded() {
        guard let store = userDictionaryStore else {
            return
        }
        let currentFingerprint = store.fingerprint()
        if currentFingerprint == lastUserDictionaryFingerprint {
            return
        }

        let snapshot = store.load()
        var rubyToWords: [String: [String]] = [:]
        var rubyToSeenWords: [String: Set<String>] = [:]
        var elements: [DicdataElement] = []
        elements.reserveCapacity(snapshot.entries.count)

        for entry in snapshot.entries {
            let ruby = entry.katakanaRuby
            if rubyToSeenWords[ruby, default: []].insert(entry.word).inserted {
                rubyToWords[ruby, default: []].append(entry.word)
            }
            let score: PValue = -10
            elements.append(
                DicdataElement(
                    word: entry.word,
                    ruby: ruby,
                    cid: entry.partOfSpeech.cid,
                    mid: entry.partOfSpeech.mid,
                    value: score,
                    metadata: .isFromUserDictionary
                )
            )
        }

        var loudsEntries: [DicdataElement] = []
        var dynamicEntries: [DicdataElement] = []
        if let charIDMap {
            for element in elements {
                if !element.ruby.isEmpty && element.ruby.allSatisfy({ charIDMap[$0] != nil }) {
                    loudsEntries.append(element)
                } else {
                    dynamicEntries.append(element)
                }
            }
        } else {
            dynamicEntries = elements
        }

        let previousDir = activeUserDictionaryContainerURL
        let nextRevision = userDictionaryRevision &+ 1
        let newRevDir = userDictionaryCacheRootURL.appendingPathComponent("rev-\(nextRevision)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: newRevDir, withIntermediateDirectories: true)
            if !loudsEntries.isEmpty, let charIDMap {
                try DictionaryBuilder.exportDictionary(
                    entries: loudsEntries,
                    to: newRevDir,
                    baseName: "user",
                    shardByFirstCharacter: false,
                    char2UInt8: charIDMap
                )
            }
            activeUserDictionaryContainerURL = newRevDir
            userDictionaryRevision = nextRevision
            if previousDir != learningFallbackContainerURL, previousDir != newRevDir {
                try? FileManager.default.removeItem(at: previousDir)
            }
        } catch {
            // Fall back to dynamicUserDictionary if LOUDS export fails so exact matches remain usable.
            dynamicEntries = elements
            try? FileManager.default.removeItem(at: newRevDir)
        }

        converter.importDynamicUserDictionary(dynamicEntries)
        exactUserWordsByRuby = rubyToWords
        lastUserDictionaryFingerprint = currentFingerprint
    }

    public func convert(romaji: String, leftContext: String = "") -> ConversionResultSet {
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
        reloadUserDictionaryIfNeeded()
        return convertComposingText(
            Self.makeComposingText(fromRomaji: romaji),
            rawInput: romaji,
            leftContext: leftContext,
            allowMixedASCIISplit: true,
            updateLastCandidates: true
        )
    }

    public func convertKana(_ hiragana: String, rawRomaji: String, leftContext: String = "") -> ConversionResultSet {
        guard !hiragana.isEmpty else {
            return ConversionResultSet(
                candidates: [],
                originalRomaji: rawRomaji,
                hiragana: "",
                katakana: "",
                usedZenzai: false,
                elapsedMilliseconds: 0
            )
        }
        reloadUserDictionaryIfNeeded()
        return convertComposingText(
            Self.makeDirectComposingText(fromKana: hiragana),
            rawInput: rawRomaji,
            leftContext: leftContext,
            allowMixedASCIISplit: true,
            updateLastCandidates: true
        )
    }

    private func convertComposingText(
        _ composingText: ComposingText,
        rawInput: String,
        leftContext: String,
        allowMixedASCIISplit: Bool,
        updateLastCandidates: Bool
    ) -> ConversionResultSet {
        let start = CFAbsoluteTimeGetCurrent()
        converter.stopComposition()

        let hiragana = composingText.convertTarget
        let katakana = Self.hiraganaToKatakana(hiragana)
        let exactUserWords = exactUserWordsByRuby[katakana] ?? []

        let hasAlphanumeric = rawInput.unicodeScalars.contains { scalar in
            (0x61...0x7A).contains(scalar.value)
                || (0x41...0x5A).contains(scalar.value)
                || (0x30...0x39).contains(scalar.value)
                || scalar.value >= 0x3000
        }
        if !hasAlphanumeric && exactUserWords.isEmpty {
            // Skip Zenzai inference on pure punctuation so output stays deterministic and low-latency.
            let candidates = Self.punctuationOnlyCandidates(for: rawInput, mappedJapanese: hiragana)
            if updateLastCandidates {
                lastCandidateObjects = Array(repeating: nil, count: candidates.count)
            }
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return ConversionResultSet(
                candidates: candidates,
                originalRomaji: rawInput,
                hiragana: hiragana,
                katakana: katakana,
                usedZenzai: false,
                elapsedMilliseconds: elapsed
            )
        }

        let memoryDir = learningDirectoryURL ?? learningFallbackContainerURL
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
            sharedContainerURL: activeUserDictionaryContainerURL,
            textReplacer: textReplacer,
            specialCandidateProviders: KanaKanjiConverter.defaultSpecialCandidateProviders,
            zenzaiMode: zenzaiMode,
            preloadDictionary: true,
            metadata: .init(versionString: Self.versionString)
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

        func usesUserDictionary(_ candidate: Candidate) -> Bool {
            candidate.data.contains { $0.metadata.contains(.isFromUserDictionary) }
        }

        var userDictFullMatches = fullMatchCandidates.filter(usesUserDictionary)
        if modelURL != nil,
           exactUserWords.isEmpty,
           userDictFullMatches.isEmpty,
           exactUserWordsByRuby.keys.contains(where: { !$0.isEmpty && katakana.contains($0) })
        {
            // Zenzai v3 receives a v2-style "辞書:" tag and can evict multi-clause user-dictionary candidates;
            // only restore them when the dictionary-only Viterbi #1 itself picks a user-dictionary entry.
            let fallbackOptions = ConvertRequestOptions(
                N_best: 10,
                needTypoCorrection: false,
                requireJapanesePrediction: false,
                requireEnglishPrediction: false,
                keyboardLanguage: .ja_JP,
                englishCandidateInRoman2KanaInput: false,
                fullWidthRomanCandidate: false,
                halfWidthKanaCandidate: false,
                learningType: .nothing,
                memoryDirectoryURL: memoryDir,
                sharedContainerURL: activeUserDictionaryContainerURL,
                textReplacer: textReplacer,
                specialCandidateProviders: KanaKanjiConverter.defaultSpecialCandidateProviders,
                zenzaiMode: .off,
                preloadDictionary: true,
                metadata: .init(versionString: Self.versionString)
            )
            converter.stopComposition()
            let fallbackResult = converter.requestCandidates(composingText, options: fallbackOptions)
            let fallbackFullMatches = fallbackResult.mainResults.filter { candidate in
                let rubyLength = candidate.data.reduce(0) { $0 + $1.ruby.count }
                return rubyLength == targetRubyCount || candidate.rubyCount == targetRubyCount
            }
            if let top = fallbackFullMatches.first, usesUserDictionary(top) {
                userDictFullMatches = fallbackFullMatches.filter(usesUserDictionary)
            }
        }

        var prioritizedFullMatches: [Candidate] = []
        var mixedCandidates: [String] = []
        if allowMixedASCIISplit,
           exactUserWords.isEmpty,
           let segments = Self.splitMixedASCIILetterAndJapaneseSegments(hiragana: hiragana, rawInput: rawInput)
        {
            var runningContext = leftContext
            var segmentOptions: [(isJapanese: Bool, options: [String])] = []
            segmentOptions.reserveCapacity(segments.count)
            for segment in segments {
                switch segment {
                case .ascii(let literal):
                    runningContext += literal
                    segmentOptions.append((isJapanese: false, options: [literal]))
                case .japanese(let kana):
                    let subResult = convertComposingText(
                        Self.makeDirectComposingText(fromKana: kana),
                        rawInput: kana,
                        leftContext: runningContext,
                        allowMixedASCIISplit: false,
                        updateLastCandidates: false
                    )
                    let options = subResult.candidates.isEmpty ? [kana] : subResult.candidates
                    runningContext += options[0]
                    segmentOptions.append((isJapanese: true, options: options))
                }
            }

            let japaneseIndices = segmentOptions.indices.filter { segmentOptions[$0].isJapanese }
            if japaneseIndices.count == 1, let jpIndex = japaneseIndices.first {
                let prefix = segmentOptions[..<jpIndex].map { $0.options[0] }.joined()
                let suffix = segmentOptions[(jpIndex + 1)...].map { $0.options[0] }.joined()
                mixedCandidates = segmentOptions[jpIndex].options.map { prefix + $0 + suffix }
            } else if japaneseIndices.count >= 2 {
                if segments.map(\.text).joined() == hiragana {
                    prioritizedFullMatches = fullMatchCandidates.filter {
                        Self.candidatePreservesASCIISegments($0.text, segments: segments)
                    }
                }
                let baseParts = segmentOptions.map { $0.options[0] }
                mixedCandidates.append(baseParts.joined())
                for jpIndex in japaneseIndices {
                    let alternatives = segmentOptions[jpIndex].options.dropFirst().prefix(3)
                    for alt in alternatives {
                        var parts = baseParts
                        parts[jpIndex] = alt
                        mixedCandidates.append(parts.joined())
                    }
                }
            }
        }

        for word in exactUserWords {
            let matched = fullMatchCandidates.first(where: { $0.text == word })
                ?? result.mainResults.first(where: { $0.text == word })
            appendCandidate(word, object: matched)
        }

        for candidate in userDictFullMatches {
            appendCandidate(candidate.text, object: candidate)
        }

        for candidate in prioritizedFullMatches {
            appendCandidate(candidate.text, object: candidate)
        }

        for rescued in mixedCandidates {
            appendCandidate(rescued, object: nil)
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
        appendCandidate(rawInput, object: nil)

        if updateLastCandidates {
            lastCandidateObjects = orderedObjects
        }

        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return ConversionResultSet(
            candidates: orderedTexts,
            originalRomaji: rawInput,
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

    public static func romajiToHiragana(_ romaji: String) -> String {
        guard !romaji.isEmpty else { return "" }
        return makeComposingText(fromRomaji: romaji).convertTarget
    }

    public static func hiraganaToKatakana(_ text: String) -> String {
        shiftKanaScalars(text, in: 0x3041...0x3096, delta: 0x60)
    }

    public static func katakanaToHiragana(_ text: String) -> String {
        shiftKanaScalars(text, in: 0x30A1...0x30F6, delta: -0x60)
    }

    public static func toFullWidthRoman(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.value == 0x20, let fullSpace = UnicodeScalar(0x3000) {
                scalars.append(fullSpace)
            } else if (0x21...0x7E).contains(scalar.value),
                      let shifted = UnicodeScalar(scalar.value + 0xFEE0)
            {
                scalars.append(shifted)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    public static func toHalfWidthKatakana(_ text: String) -> String {
        let katakana = hiraganaToKatakana(text)
        return katakana.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? katakana
    }

    public static func capitalizedASCII(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var didCapitalize = false
        for ch in text {
            if ch.isASCII && ch.isLetter {
                if !didCapitalize {
                    result.append(contentsOf: ch.uppercased())
                    didCapitalize = true
                } else {
                    result.append(contentsOf: ch.lowercased())
                }
            } else {
                result.append(ch)
            }
        }
        return result
    }

    public static func romajiSubstringsForKanaRanges(romaji: String, kanaLengths: [Int]) -> [String] {
        guard !kanaLengths.isEmpty else { return [] }
        let romajiChars = Array(romaji)
        let mapped = makeMappedComposingText(fromRomaji: romaji)
        let composingText = mapped.composingText
        let inputBoundaryToRomajiIndex = mapped.inputBoundaryToRomajiIndex
        let kanaChars = Array(composingText.convertTarget)
        let totalKana = kanaChars.count
        let boundaryMap = composingText.inputIndexToSurfaceIndexMap()

        var surfaceToInput: [Int: Int] = [0: 0, totalKana: romajiChars.count]
        for (inputIdx, surfaceIdx) in boundaryMap where inputIdx >= 0 && inputIdx < inputBoundaryToRomajiIndex.count {
            let romajiIdx = inputBoundaryToRomajiIndex[inputIdx]
            if surfaceIdx == totalKana {
                surfaceToInput[surfaceIdx] = romajiChars.count
            } else if let existing = surfaceToInput[surfaceIdx] {
                surfaceToInput[surfaceIdx] = min(existing, romajiIdx)
            } else {
                surfaceToInput[surfaceIdx] = romajiIdx
            }
        }

        var slices: [String] = []
        slices.reserveCapacity(kanaLengths.count)
        var cursor = 0
        for length in kanaLengths {
            let clampedLength = max(0, min(length, totalKana - cursor))
            let end = cursor + clampedLength
            defer { cursor = end }
            guard clampedLength > 0 else {
                slices.append("")
                continue
            }
            if let iStart = surfaceToInput[cursor], let iEnd = surfaceToInput[end], iStart <= iEnd {
                slices.append(String(romajiChars[iStart..<iEnd]))
            } else {
                let kanaSlice = String(kanaChars[cursor..<end])
                slices.append(kanaSlice.applyingTransform(.latinToHiragana, reverse: true) ?? kanaSlice)
            }
        }
        return slices
    }

    private enum MixedPhraseSegment: Equatable {
        case ascii(String)
        case japanese(String)

        var text: String {
            switch self {
            case .ascii(let value), .japanese(let value):
                value
            }
        }
    }

    private static func candidatePreservesASCIISegments(_ text: String, segments: [MixedPhraseSegment]) -> Bool {
        if case .ascii(let first) = segments.first, !text.hasPrefix(first) {
            return false
        }
        if case .ascii(let last) = segments.last, !text.hasSuffix(last) {
            return false
        }
        var searchStart = text.startIndex
        for segment in segments {
            guard case .ascii(let literal) = segment else { continue }
            guard let found = text.range(of: literal, range: searchStart..<text.endIndex) else {
                return false
            }
            searchStart = found.upperBound
        }
        return true
    }

    private static func isPrintableASCII(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        return (0x21...0x7E).contains(scalar.value)
    }

    private static func isLowercaseASCII(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        return (0x61...0x7A).contains(scalar.value)
    }

    private static func isUppercaseASCII(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        return (0x41...0x5A).contains(scalar.value)
    }

    private static func containsASCIILetter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        }
    }

    private static func splitMixedASCIILetterAndJapaneseSegments(
        hiragana: String,
        rawInput: String
    ) -> [MixedPhraseSegment]? {
        let hChars = Array(hiragana)
        let rChars = Array(rawInput)
        var segments: [MixedPhraseSegment] = []

        func appendSegment(_ newSegment: MixedPhraseSegment) {
            if let last = segments.last {
                switch (last, newSegment) {
                case (.ascii(let lhs), .ascii(let rhs)):
                    segments[segments.count - 1] = .ascii(lhs + rhs)
                    return
                case (.japanese(let lhs), .japanese(let rhs)):
                    segments[segments.count - 1] = .japanese(lhs + rhs)
                    return
                default:
                    break
                }
            }
            segments.append(newSegment)
        }

        var hIdx = 0
        var rIdx = 0
        var trackingLeadingPrefix = true

        while hIdx < hChars.count {
            let ch = hChars[hIdx]
            if isPrintableASCII(ch) {
                var asciiRun = ""
                while hIdx < hChars.count {
                    let current = hChars[hIdx]
                    if isPrintableASCII(current) {
                        asciiRun.append(current)
                        if trackingLeadingPrefix && rIdx < rChars.count && rChars[rIdx] == current {
                            rIdx += 1
                        }
                        hIdx += 1
                    } else if current == "っ",
                              hIdx + 1 < hChars.count,
                              isLowercaseASCII(hChars[hIdx + 1])
                    {
                        let next = hChars[hIdx + 1]
                        if trackingLeadingPrefix && rIdx < rChars.count && rChars[rIdx] == next {
                            asciiRun.append(rChars[rIdx])
                            rIdx += 1
                            hIdx += 1
                        } else if !trackingLeadingPrefix {
                            asciiRun.append(next)
                            hIdx += 1
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                if containsASCIILetter(asciiRun) {
                    appendSegment(.ascii(asciiRun))
                } else {
                    appendSegment(.japanese(asciiRun))
                    trackingLeadingPrefix = false
                }
            } else if ch == "っ",
                      hIdx + 1 < hChars.count,
                      isLowercaseASCII(hChars[hIdx + 1])
            {
                // roman2kana turns doubled consonants in abbreviations (ssh, http, css) into "っ" + second consonant.
                let next = hChars[hIdx + 1]
                var asciiRun = ""
                if trackingLeadingPrefix && rIdx < rChars.count && rChars[rIdx] == next {
                    asciiRun.append(rChars[rIdx])
                    rIdx += 1
                    hIdx += 1
                } else if !trackingLeadingPrefix {
                    asciiRun.append(next)
                    hIdx += 1
                } else {
                    appendSegment(.japanese(String(ch)))
                    trackingLeadingPrefix = false
                    hIdx += 1
                    continue
                }
                while hIdx < hChars.count {
                    let current = hChars[hIdx]
                    if isPrintableASCII(current) {
                        asciiRun.append(current)
                        if trackingLeadingPrefix && rIdx < rChars.count && rChars[rIdx] == current {
                            rIdx += 1
                        }
                        hIdx += 1
                    } else if current == "っ",
                              hIdx + 1 < hChars.count,
                              isLowercaseASCII(hChars[hIdx + 1])
                    {
                        let repeated = hChars[hIdx + 1]
                        if trackingLeadingPrefix && rIdx < rChars.count && rChars[rIdx] == repeated {
                            asciiRun.append(rChars[rIdx])
                            rIdx += 1
                            hIdx += 1
                        } else if !trackingLeadingPrefix {
                            asciiRun.append(repeated)
                            hIdx += 1
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                appendSegment(.ascii(asciiRun))
            } else {
                appendSegment(.japanese(String(ch)))
                trackingLeadingPrefix = false
                hIdx += 1
            }
        }

        let hasASCII = segments.contains {
            if case .ascii = $0 { return true }
            return false
        }
        let hasJapanese = segments.contains {
            if case .japanese(let text) = $0 {
                return text.unicodeScalars.contains { $0.value >= 0x3000 }
            }
            return false
        }
        guard hasASCII, hasJapanese else {
            return nil
        }
        return segments
    }

    private static func makeDirectComposingText(fromKana hiragana: String) -> ComposingText {
        var composingText = ComposingText()
        let elements = hiragana.map { ComposingText.InputElement(piece: .character($0), inputStyle: .direct) }
        composingText.insertAtCursorPosition(elements)
        return composingText
    }

    private static func shiftKanaScalars(_ text: String, in range: ClosedRange<UInt32>, delta: Int32) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if range.contains(scalar.value),
               let shifted = UnicodeScalar(UInt32(Int32(scalar.value) + delta))
            {
                scalars.append(shifted)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    private static func makeComposingText(fromRomaji romaji: String) -> ComposingText {
        makeMappedComposingText(fromRomaji: romaji).composingText
    }

    private static func makeMappedComposingText(
        fromRomaji romaji: String
    ) -> (composingText: ComposingText, inputBoundaryToRomajiIndex: [Int]) {
        let romajiChars = Array(romaji)
        var composingText = ComposingText()
        var elements: [ComposingText.InputElement] = []
        elements.reserveCapacity(romajiChars.count + 2)
        var inputBoundaryToRomajiIndex: [Int] = [0]
        inputBoundaryToRomajiIndex.reserveCapacity(romajiChars.count + 3)

        var lastStyle: InputStyle?
        func appendElement(_ element: ComposingText.InputElement, romajiBoundary: Int) {
            // Switching inputStyle starts a new ConvertTargetElement without flushing trailing "n" in roman2kana.
            if element.inputStyle == .direct && lastStyle == .roman2kana {
                elements.append(.init(piece: .compositionSeparator, inputStyle: .roman2kana))
                inputBoundaryToRomajiIndex.append(romajiBoundary - 1)
            }
            elements.append(element)
            inputBoundaryToRomajiIndex.append(romajiBoundary)
            lastStyle = element.inputStyle
        }

        for (index, ch) in romajiChars.enumerated() {
            let nextBoundary = index + 1
            switch ch {
            case "-":
                appendElement(.init(piece: .character("ー"), inputStyle: .direct), romajiBoundary: nextBoundary)
            case ",":
                appendElement(.init(piece: .character("、"), inputStyle: .direct), romajiBoundary: nextBoundary)
            case ".":
                appendElement(.init(piece: .character("。"), inputStyle: .direct), romajiBoundary: nextBoundary)
            case "?":
                appendElement(.init(piece: .character("？"), inputStyle: .direct), romajiBoundary: nextBoundary)
            case "!":
                appendElement(.init(piece: .character("！"), inputStyle: .direct), romajiBoundary: nextBoundary)
            case "'":
                appendElement(.init(piece: .compositionSeparator, inputStyle: .roman2kana), romajiBoundary: nextBoundary)
            default:
                if isUppercaseASCII(ch) {
                    appendElement(.init(piece: .character(ch), inputStyle: .direct), romajiBoundary: nextBoundary)
                } else {
                    appendElement(.init(piece: .character(ch), inputStyle: .roman2kana), romajiBoundary: nextBoundary)
                }
            }
        }
        // Appending compositionSeparator flushes trailing single "n" via roman2kana's built-in rule without doubling "nn".
        if lastStyle == .roman2kana {
            elements.append(.init(piece: .compositionSeparator, inputStyle: .roman2kana))
            inputBoundaryToRomajiIndex.append(romajiChars.count)
        }
        composingText.insertAtCursorPosition(elements)
        return (composingText, inputBoundaryToRomajiIndex)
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
