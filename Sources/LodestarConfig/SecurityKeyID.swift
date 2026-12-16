import Foundation

public enum SecurityKeyID {
    public static func isValid(_ id: String) -> Bool {
        let parts = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let driver = parts.first, let instance = parts.last else { return false }
        return !driver.isEmpty && !instance.isEmpty && !driver.contains(where: \.isWhitespace)
    }

    public static func displayName(slot: String) -> String {
        let words = slot.split(separator: " ").filter { word in
            !word.contains("+") && word.caseInsensitiveCompare("CCID") != .orderedSame
        }
        return words.isEmpty ? slot : words.joined(separator: " ")
    }
}
