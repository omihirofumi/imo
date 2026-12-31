public struct RomajiBuffer: Sendable, Equatable {
    public static let defaultMaxCapacity = 256

    public private(set) var text: String = ""
    public let maxCapacity: Int

    public init(maxCapacity: Int = defaultMaxCapacity) {
        self.maxCapacity = max(1, maxCapacity)
    }

    public var isEmpty: Bool {
        text.isEmpty
    }

    public var utf16Count: Int {
        text.utf16.count
    }

    public var scalarCount: Int {
        text.unicodeScalars.count
    }

    public mutating func reset() {
        text.removeAll(keepingCapacity: true)
    }

    public mutating func deleteLast() {
        guard !text.isEmpty else { return }
        text.removeLast()
    }

    @discardableResult
    public mutating func record(character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            reset()
            return false
        }

        let value = scalar.value
        let isLowercaseASCII = (0x61...0x7A).contains(value)
        let isUppercaseASCII = (0x41...0x5A).contains(value)
        let isDigit = (0x30...0x39).contains(value)
        let isPunctuation = character == "." || character == "," || character == "?" || character == "!"
        // Keep leading hyphen excluded so CLI flags like -nihongo do not convert to ー.
        let isIntraPhraseHyphen = !text.isEmpty && character == "-"
        let isDisambiguatingApostrophe = character == "'" && text.last == "n"

        if isLowercaseASCII || isUppercaseASCII || isDigit || isPunctuation || isIntraPhraseHyphen || isDisambiguatingApostrophe {
            if text.unicodeScalars.count >= maxCapacity {
                text.removeFirst()
            }
            text.append(character)
            return true
        }

        reset()
        return false
    }

    public mutating func recordString(_ string: String) {
        for character in string {
            record(character: character)
        }
    }
}
