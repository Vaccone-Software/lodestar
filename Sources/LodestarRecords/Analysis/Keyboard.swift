import Foundation

public enum Keyboard {
    public struct Key: Equatable, Sendable {
        public let row: Int
        public let column: Double
        public let hand: Int
        public let finger: Int
    }

    static let layout: [Character: Key] = {
        let rows: [(Int, Double, String)] = [
            (0, 0.0, "qwertyuiop"),
            (1, 0.25, "asdfghjkl"),
            (2, 0.75, "zxcvbnm"),
        ]
        let fingers = [3, 2, 1, 0, 0, 0, 0, 1, 2, 3]
        let hands = [0, 0, 0, 0, 0, 1, 1, 1, 1, 1]
        var keys: [Character: Key] = [:]
        for (row, stagger, letters) in rows {
            for (index, letter) in letters.enumerated() {
                keys[letter] = Key(row: row, column: Double(index) + stagger,
                                   hand: hands[min(index, 9)],
                                   finger: fingers[min(index, 9)])
            }
        }
        return keys
    }()

    public static func key(_ letter: String) -> Key? {
        guard let character = letter.lowercased().first else { return nil }
        return layout[character]
    }

    public static func digraph(_ from: String, _ to: String) -> (sameHand: Double,
                                                                 sameFinger: Double,
                                                                 rowDistance: Double)
    {
        guard let a = key(from), let b = key(to) else { return (0, 0, 0) }
        return (a.hand == b.hand ? 1 : 0,
                a.hand == b.hand && a.finger == b.finger ? 1 : 0,
                Double(abs(a.row - b.row)))
    }
}
