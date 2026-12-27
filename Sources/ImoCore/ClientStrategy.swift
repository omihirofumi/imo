import Foundation

public struct TextReplacementRange: Sendable, Equatable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

public enum ReplacementStrategy: Sendable, Equatable {
    case nativeReplacement(range: TextReplacementRange, matchedRomaji: String)
    case terminalBackspace(deleteCount: Int, romaji: String)
    case abortStaleBuffer
}

public struct ClientStrategy: Sendable {
    public static let knownTerminalBundleIdentifiers: Set<String> = [
        "com.superlogical.rex",
        "com.mitchellh.ghostty",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "dev.warp.Warp-Stable",
    ]

    public static func isKnownTerminal(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return knownTerminalBundleIdentifiers.contains(bundleIdentifier)
    }

    public static func decide(
        bundleIdentifier: String?,
        selectedRangeLocation: Int?,
        selectedRangeLength: Int,
        precedingText: String?,
        buffer: RomajiBuffer
    ) -> ReplacementStrategy {
        guard !buffer.isEmpty else {
            return .abortStaleBuffer
        }

        if isKnownTerminal(bundleIdentifier: bundleIdentifier) {
            return .terminalBackspace(deleteCount: buffer.scalarCount, romaji: buffer.text)
        }

        guard let selectedRangeLocation else {
            return .terminalBackspace(deleteCount: buffer.scalarCount, romaji: buffer.text)
        }

        guard selectedRangeLocation > 0, selectedRangeLength == 0 else {
            return .abortStaleBuffer
        }

        guard let precedingText, !precedingText.isEmpty else {
            return .abortStaleBuffer
        }

        let romaji = buffer.text
        var candidateStart = romaji.startIndex
        while candidateStart < romaji.endIndex {
            let suffix = String(romaji[candidateStart...])
            let suffixUTF16Count = suffix.utf16.count
            if suffixUTF16Count <= selectedRangeLocation && precedingText.hasSuffix(suffix) {
                return .nativeReplacement(
                    range: TextReplacementRange(
                        location: selectedRangeLocation - suffixUTF16Count,
                        length: suffixUTF16Count
                    ),
                    matchedRomaji: suffix
                )
            }
            candidateStart = romaji.index(after: candidateStart)
        }

        return .abortStaleBuffer
    }
}
