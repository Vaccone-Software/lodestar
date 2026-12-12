import CoreGraphics
import Synchronization

public enum Keys {
    public static let ansi: [Int64: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c",
        9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7",
        28: "8", 29: "0", 31: "o", 32: "u", 34: "i", 35: "p", 37: "l", 38: "j",
        40: "k", 41: ";", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".",
        36: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape",
        50: "`", 33: "[", 30: "]", 39: "'", 24: "=", 27: "-", 42: "\\",
        123: "left", 124: "right", 125: "down", 126: "up",
        117: "forwarddelete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
    ]

    public static let characterCodes: Set<Int64> =
        Set(ansi.filter { $0.value.count == 1 }.keys)

    private struct Tables {
        var names: [Int64: String] = Keys.ansi
        var codes: [String: Int64] = Keys.reverse(Keys.ansi)
        var layout: [Int64: String] = [:]
        var overrides: [Int64: String] = [:]
    }

    private static let tables = Mutex(Tables())
    private static let keepKeycode = Atomic<Int64>(9) // ANSI "v"

    public static var names: [Int64: String] {
        tables.withLock { $0.names }
    }

    public static var codes: [String: Int64] {
        tables.withLock { $0.codes }
    }

    /// Lock-free read of the keycode currently mapped to `"v"` (or `-1` if unmapped).
    public static var vKeycode: Int64 {
        keepKeycode.load(ordering: .relaxed)
    }

    public static func apply(overrides: [Int64: String]) {
        tables.withLock {
            $0.overrides = overrides
            rebuild(&$0)
        }
    }

    public static func apply(layout: [Int64: String]) {
        tables.withLock {
            $0.layout = layout
            rebuild(&$0)
        }
    }

    private static func rebuild(_ t: inout Tables) {
        let overrides = t.overrides
        let names = ansi
            .merging(t.layout) { _, adopted in adopted }
            .merging(overrides) { _, override in override }
        var reversed = reverse(names)
        for (code, name) in overrides.sorted(by: { $0.key > $1.key }) where names[code] == name {
            reversed[name] = code
        }
        t.names = names
        t.codes = reversed
        keepKeycode.store(reversed["v"] ?? -1, ordering: .relaxed)
    }

    public static func layoutOverlay(translated: [Int64: String]) -> [Int64: String] {
        let usable = translated.filter { code, char in
            guard characterCodes.contains(code), char.count == 1,
                  let first = char.first else { return false }
            return first.isASCII && !first.isWhitespace && first.asciiValue.map { $0 > 32 } == true
        }.mapValues { $0.lowercased() }

        let ansiNames = ansi.filter { characterCodes.contains($0.key) }.values.sorted()
        func keepsEveryName(_ overlay: [Int64: String]) -> Bool {
            var table = ansi
            for (code, char) in overlay {
                table[code] = char
            }
            let names = table.filter { characterCodes.contains($0.key) }.values.sorted()
            return names == ansiNames
        }

        if keepsEveryName(usable) {
            return usable
        }
        let lettersAndDigits = usable.filter { _, char in
            let first = char.first!
            return first.isLetter || first.isNumber
        }
        if keepsEveryName(lettersAndDigits) {
            return lettersAndDigits
        }
        return [:]
    }

    private static func reverse(_ table: [Int64: String]) -> [String: Int64] {
        var reversed: [String: Int64] = [:]
        for (code, name) in table.sorted(by: { $0.key < $1.key }) {
            if reversed[name] == nil {
                reversed[name] = code
            }
        }
        return reversed
    }

    public static let shifted: [String: String] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&",
        "8": "*", "9": "(", "0": ")", "-": "_", "=": "+", "[": "{", "]": "}",
        "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~",
    ]

    public static func character(for key: String, shift: Bool) -> String? {
        if key == "space" {
            return " "
        }
        guard key.count == 1, let first = key.first else { return nil }
        if first.isLetter {
            return shift ? key.uppercased() : key
        }
        return shift ? shifted[key] : key
    }

    public static func isValidName(_ name: String) -> Bool {
        ansi.values.contains(name)
    }

    public static func name(for keycode: Int64) -> String? {
        tables.withLock { $0.names[keycode] }
    }

    public static func code(for name: String) -> Int64? {
        tables.withLock { $0.codes[name] }
    }
}
