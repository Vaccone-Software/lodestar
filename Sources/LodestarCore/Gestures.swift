import Foundation

public enum Gestures {
    public struct Verb: Sendable {
        public let name: String
        public let keys: [String]
        public let about: String
    }

    public static let reservedLetters: Set<String> = []

    public static let graphLetters: [String] =
        "abcdefghijklmnopqrstuvwxyz".map(String.init).filter { !reservedLetters.contains($0) }

    public static let roster: [Verb] = [
        Verb(name: "launcher", keys: ["space"], about: "lode space, the app launcher"),
        Verb(name: "graph", keys: graphLetters, about: "lode letter chains to your apps"),
        Verb(name: "web-bar", keys: ["return"], about: "lode ⏎, links and search"),
        Verb(name: "commands", keys: ["-"], about: "lode - the commands bar, the focused app's verbs"),
        Verb(name: "draft", keys: ["."], about: "lode . speak into the draft, ⇧. revise the field in it"),
        Verb(name: "scroll", keys: ["`"], about: "lode ` , keyboard scrolling"),
        Verb(name: "hints", keys: [";"], about: "lode ; click hints, a letter clicks"),
        Verb(name: "breaths", keys: ["'"], about: "lode ', saved layouts"),
        Verb(name: "maximize", keys: ["0"], about: "lode 0 fill the display with the focused window, ⇧0 beside"),
        Verb(name: "index-jump", keys: (1 ... 9).map(String.init), about: "lode 1…9 jump, ⇧1…9 slide"),
        Verb(name: "flip-orientation", keys: ["\\"], about: "lode \\, flip the layout axis"),
        Verb(name: "layout-undo", keys: ["left", "right"], about: "lode ← undo, lode → redo"),
        Verb(name: "display-move", keys: ["[", "]"], about: "lode [ and ], move across displays"),
        Verb(name: "select", keys: ["/"], about: "lode /, select text by typing it"),
        Verb(name: "settings", keys: [","], about: "lode , , the settings window"),
    ]

    public static let keysByName: [String: [String]] =
        Dictionary(uniqueKeysWithValues: roster.map { ($0.name, $0.keys) })

    public static func disabledKeys(from toggles: [String: Bool]) -> Set<String> {
        var keys = Set<String>()
        for (name, enabled) in toggles where !enabled {
            keys.formUnion(keysByName[name] ?? [])
        }
        return keys
    }
}
