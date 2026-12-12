import Foundation
import Synchronization

public enum ColorNames {
    struct Entry {
        let name: String
        let lab: (l: Double, a: Double, b: Double)
        let chroma: Double
        let hue: Double
        let vague: Bool
        let grey: Bool
        let isNeutralGrey: Bool
        let penaltySquared: Double
    }

    private struct CacheKey: Hashable {
        let red: UInt64
        let green: UInt64
        let blue: UInt64
    }

    private static let cache = Mutex<[CacheKey: String]>([:])
    private static let maxCacheEntries = 512

    static let entries: [Entry] = table.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "\t")
        guard parts.count == 2, let value = UInt32(parts[1], radix: 16) else { return nil }
        let name = String(parts[0])
        let words = Set(name.split(separator: " ").map(String.init))
        let lab = oklab(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                        blue: Double(value & 0xFF) / 255)
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        let hue = atan2(lab.b, lab.a) * 180 / .pi
        let vague = name.contains("ish ") || name.hasSuffix("ish")
            || !words.isDisjoint(with: ["Orangey", "Browny", "Purpley", "Purply", "Greeny",
                                        "Bluey", "Reddy", "Yellowy", "Pinky"])
        let grey = !words.isDisjoint(with: ["Grey", "Black", "White", "Silver", "Charcoal"])
        return Entry(name: name, lab: lab, chroma: chroma, hue: hue, vague: vague, grey: grey,
                     isNeutralGrey: grey && chroma < neutral,
                     penaltySquared : vague ? vaguePenalty * vaguePenalty: 1)
    }

    private static let neutral = 0.02
    private static let lightnessWeight = 0.6
    private static let vaguePenalty = 1.5
    private static let hueReach = 45.0

    public static func name(for color: ClipColor) -> String {
        let key = CacheKey(red: color.red.bitPattern, green: color.green.bitPattern, blue: color.blue.bitPattern)
        if let cached = cache.withLock({ $0[key] }) {
            return cached
        }
        let lab = oklab(red: color.red, green: color.green, blue: color.blue)
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        let grey = chroma < neutral || (lab.l < 0.2 && chroma < 0.04)
        let hue = atan2(lab.b, lab.a) * 180 / .pi
        var bestDistanceSquared = Double.infinity
        var bestName: String?
        for entry in entries {
            if grey != entry.isNeutralGrey {
                continue
            }
            if !grey, entry.chroma < neutral {
                continue
            }
            if !grey, chroma >= 0.025, entry.chroma >= 0.025 {
                var apart = abs(hue - entry.hue)
                apart = min(apart, 360 - apart)
                if apart > hueReach {
                    continue
                }
            }
            let dl = (lab.l - entry.lab.l) * lightnessWeight, da = lab.a - entry.lab.a, db = lab.b - entry.lab.b
            let distanceSquared = (dl * dl + da * da + db * db) * entry.penaltySquared
            if distanceSquared < bestDistanceSquared {
                bestDistanceSquared = distanceSquared
                bestName = entry.name
            }
        }
        let resolved = bestName ?? (grey ? "Grey" : "Color")
        cache.withLock { store in
            if store.count >= maxCacheEntries {
                store.removeAll(keepingCapacity: true)
            }
            store[key] = resolved
        }
        return resolved
    }

    static func oklab(red: Double, green: Double, blue: Double) -> (l: Double, a: Double, b: Double) {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
}

public extension ClipColor {
    var name: String {
        ColorNames.name(for: self)
    }
}
