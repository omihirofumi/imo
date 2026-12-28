import Darwin
import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

public enum UserDictionaryPartOfSpeech: String, CaseIterable, Sendable, Equatable {
    case properNoun = "固有名詞"
    case commonNoun = "一般名詞"
    case personName = "人名"
    case familyName = "姓"
    case givenName = "名"
    case organization = "組織"
    case placeName = "地名"
    case symbol = "記号"

    public var cid: Int {
        switch self {
        case .properNoun: CIDData.固有名詞.cid
        case .commonNoun: CIDData.一般名詞.cid
        case .personName: CIDData.人名一般.cid
        case .familyName: CIDData.人名姓.cid
        case .givenName: CIDData.人名名.cid
        case .organization: CIDData.固有名詞組織.cid
        case .placeName: CIDData.地名一般.cid
        case .symbol: CIDData.記号.cid
        }
    }

    public var mid: Int {
        switch self {
        case .properNoun, .commonNoun, .personName, .placeName, .symbol: MIDData.一般.mid
        case .familyName: MIDData.人名姓.mid
        case .givenName: MIDData.人名名.mid
        case .organization: MIDData.組織.mid
        }
    }

    public static func parse(_ raw: String) -> UserDictionaryPartOfSpeech? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return .properNoun
        }
        if let exact = Self(rawValue: trimmed) {
            return exact
        }
        switch trimmed.lowercased() {
        case "proper_noun", "proper":
            return .properNoun
        case "名詞", "common_noun", "noun":
            return .commonNoun
        case "人名一般", "person", "name":
            return .personName
        case "人名姓", "surname", "family_name":
            return .familyName
        case "人名名", "given_name", "first_name":
            return .givenName
        case "固有名詞組織", "org", "organization":
            return .organization
        case "地名一般", "place":
            return .placeName
        case "symbol":
            return .symbol
        default:
            return nil
        }
    }
}

public enum UserDictionaryError: Error, LocalizedError, Equatable, CustomStringConvertible {
    case emptyReading
    case invalidReading(String)
    case emptyWord
    case invalidWord(String)
    case invalidPartOfSpeech(String)
    case entryNotFound(reading: String, word: String?)
    case readOnlyDestination(String)
    case ioError(String)

    public var description: String {
        switch self {
        case .emptyReading:
            "よみを入力してください。"
        case .invalidReading(let raw):
            "無効なよみです（タブ・改行・空白は使用できません）: \(raw)"
        case .emptyWord:
            "単語を入力してください。"
        case .invalidWord(let raw):
            "無効な単語です（タブ・改行は使用できません）: \(raw)"
        case .invalidPartOfSpeech(let raw):
            "無効な品詞です: \(raw)"
        case .entryNotFound(let reading, let word):
            if let word {
                "登録が見つかりません: \(reading)\t\(word)"
            } else {
                "登録が見つかりません: \(reading)"
            }
        case .readOnlyDestination(let path):
            "書き込みできない辞書ファイルです: \(path)"
        case .ioError(let message):
            "辞書ファイルの読み書きに失敗しました: \(message)"
        }
    }

    public var errorDescription: String? {
        description
    }
}

public struct UserDictionaryEntry: Sendable, Equatable, Hashable {
    public let reading: String
    public let word: String
    public let partOfSpeech: UserDictionaryPartOfSpeech

    public var katakanaRuby: String {
        KanaKanjiConversionProvider.hiraganaToKatakana(reading)
    }

    public init(
        reading rawReading: String,
        word rawWord: String,
        partOfSpeech: UserDictionaryPartOfSpeech = .properNoun
    ) throws {
        self.reading = try UserDictionaryStore.normalizeReading(rawReading)
        guard !rawWord.isEmpty else {
            throw UserDictionaryError.emptyWord
        }
        guard !rawWord.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" }) else {
            throw UserDictionaryError.invalidWord(rawWord)
        }
        self.word = rawWord
        self.partOfSpeech = partOfSpeech
    }
}

public struct UserDictionaryWarning: Sendable, Equatable {
    public let lineNumber: Int
    public let message: String

    public init(lineNumber: Int, message: String) {
        self.lineNumber = lineNumber
        self.message = message
    }
}

public struct UserDictionarySnapshot: Sendable, Equatable {
    public let entries: [UserDictionaryEntry]
    public let warnings: [UserDictionaryWarning]

    public init(entries: [UserDictionaryEntry], warnings: [UserDictionaryWarning]) {
        self.entries = entries
        self.warnings = warnings
    }
}

public enum UserDictionaryFileFingerprint: Sendable, Equatable {
    case missing
    case present(dev: Int32, ino: UInt64, mtimeSec: Int, mtimeNsec: Int, size: Int64)
}

public struct UserDictionaryStore: Sendable {
    public static let changeNotificationName = Notification.Name("io.github.omihirofumi.inputmethod.Imo.userDictionaryDidChange")
    public static let environmentPathKey = "IMO_USER_DICTIONARY_PATH"

    public let fileURL: URL

    public init(fileURL: URL = UserDictionaryStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let explicit = environment[environmentPathKey], !explicit.isEmpty {
            if explicit == "~" {
                return homeDirectoryURL
            }
            if explicit.hasPrefix("~/") {
                return homeDirectoryURL.appendingPathComponent(String(explicit.dropFirst(2)), isDirectory: false)
            }
            return URL(fileURLWithPath: explicit, isDirectory: false)
        }

        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty, xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("imo/dictionary.tsv", isDirectory: false)
        }

        return homeDirectoryURL.appendingPathComponent(".config/imo/dictionary.tsv", isDirectory: false)
    }

    public static func normalizeReading(_ rawReading: String) throws -> String {
        guard !rawReading.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" }) else {
            throw UserDictionaryError.invalidReading(rawReading)
        }
        let trimmed = rawReading.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty else {
            throw UserDictionaryError.emptyReading
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw UserDictionaryError.invalidReading(rawReading)
        }

        var working = trimmed
        if isRomajiBufferCompatible(trimmed),
           trimmed.unicodeScalars.contains(where: { (0x61...0x7A).contains($0.value) })
        {
            working = KanaKanjiConversionProvider.romajiToHiragana(trimmed)
        }
        return KanaKanjiConversionProvider.katakanaToHiragana(working)
    }

    private static func isRomajiBufferCompatible(_ text: String) -> Bool {
        var previous: Character?
        for ch in text {
            guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
                return false
            }
            let value = scalar.value
            let isLowercaseASCII = (0x61...0x7A).contains(value)
            let isDigit = (0x30...0x39).contains(value)
            let isPunctuation = ch == "." || ch == "," || ch == "?" || ch == "!"
            let isIntraPhraseHyphen = previous != nil && ch == "-"
            let isDisambiguatingApostrophe = ch == "'" && previous == "n"
            guard isLowercaseASCII || isDigit || isPunctuation || isIntraPhraseHyphen || isDisambiguatingApostrophe else {
                return false
            }
            previous = ch
        }
        return !text.isEmpty
    }

    public func fingerprint() -> UserDictionaryFileFingerprint {
        var st = stat()
        guard Darwin.fstatat(AT_FDCWD, fileURL.path, &st, 0) == 0 else {
            return .missing
        }
        return .present(
            dev: st.st_dev,
            ino: st.st_ino,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size
        )
    }

    public func load() -> UserDictionarySnapshot {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return UserDictionarySnapshot(entries: [], warnings: [])
        }
        var entries: [UserDictionaryEntry] = []
        var warnings: [UserDictionaryWarning] = []

        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let line = String(rawLine)
            let leadingTrimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if leadingTrimmed.isEmpty || leadingTrimmed.hasPrefix("#") {
                continue
            }

            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 2 || columns.count == 3 else {
                warnings.append(UserDictionaryWarning(
                    lineNumber: lineNumber,
                    message: "列数が不正です（2列または3列のタブ区切りが必要です）"
                ))
                continue
            }

            let pos: UserDictionaryPartOfSpeech
            if columns.count == 3 {
                guard let parsed = UserDictionaryPartOfSpeech.parse(columns[2]) else {
                    warnings.append(UserDictionaryWarning(
                        lineNumber: lineNumber,
                        message: "無効な品詞です: \(columns[2])"
                    ))
                    continue
                }
                pos = parsed
            } else {
                pos = .properNoun
            }

            do {
                let entry = try UserDictionaryEntry(reading: columns[0], word: columns[1], partOfSpeech: pos)
                entries.append(entry)
            } catch {
                warnings.append(UserDictionaryWarning(
                    lineNumber: lineNumber,
                    message: "\(error)"
                ))
            }
        }

        return UserDictionarySnapshot(entries: entries, warnings: warnings)
    }

    public func save(_ entries: [UserDictionaryEntry]) throws {
        let fm = FileManager.default
        var lst = stat()
        let writeURL: URL
        if Darwin.lstat(fileURL.path, &lst) == 0 && (lst.st_mode & S_IFMT) == S_IFLNK {
            writeURL = fileURL.resolvingSymlinksInPath()
        } else {
            writeURL = fileURL
        }

        if fm.fileExists(atPath: writeURL.path) {
            guard fm.isWritableFile(atPath: writeURL.path) else {
                throw UserDictionaryError.readOnlyDestination(writeURL.path)
            }
        } else {
            let parent = writeURL.deletingLastPathComponent()
            if fm.fileExists(atPath: parent.path), !fm.isWritableFile(atPath: parent.path) {
                throw UserDictionaryError.readOnlyDestination(writeURL.path)
            }
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw UserDictionaryError.ioError(error.localizedDescription)
            }
        }

        let headerLines = readLeadingCommentLines(from: writeURL)
        var lines = headerLines
        lines.reserveCapacity(headerLines.count + entries.count)
        for entry in entries {
            if entry.partOfSpeech == .properNoun {
                lines.append("\(entry.reading)\t\(entry.word)")
            } else {
                lines.append("\(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)")
            }
        }
        let serialized = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        guard let data = serialized.data(using: .utf8) else {
            throw UserDictionaryError.ioError("UTF-8 encoding failed")
        }

        do {
            try data.write(to: writeURL, options: .atomic)
        } catch {
            throw UserDictionaryError.ioError(error.localizedDescription)
        }

        DistributedNotificationCenter.default().postNotificationName(
            Self.changeNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    @discardableResult
    public func add(_ entry: UserDictionaryEntry) throws -> Bool {
        var entries = load().entries
        if entries.contains(entry) {
            return false
        }
        if let existingIndex = entries.firstIndex(where: { $0.reading == entry.reading && $0.word == entry.word }) {
            entries[existingIndex] = entry
            try save(entries)
            return true
        }
        entries.append(entry)
        try save(entries)
        return true
    }

    @discardableResult
    public func remove(reading rawReading: String, word: String? = nil) throws -> [UserDictionaryEntry] {
        let normalizedReading = try Self.normalizeReading(rawReading)
        let entries = load().entries
        var removed: [UserDictionaryEntry] = []
        var kept: [UserDictionaryEntry] = []
        kept.reserveCapacity(entries.count)

        for entry in entries {
            if entry.reading == normalizedReading && (word == nil || entry.word == word) {
                removed.append(entry)
            } else {
                kept.append(entry)
            }
        }

        guard !removed.isEmpty else {
            throw UserDictionaryError.entryNotFound(reading: normalizedReading, word: word)
        }
        try save(kept)
        return removed
    }

    private func readLeadingCommentLines(from url: URL) -> [String] {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        var comments: [String] = []
        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("#") {
                comments.append(line)
            } else {
                break
            }
        }
        return comments
    }
}
