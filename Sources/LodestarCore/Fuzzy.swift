import Foundation

public enum Fuzzy {
    public static func titleAffinity(of candidate: String, against target: String) -> Int {
        let floor = 4
        let band = 1000
        let c = candidate.lowercased()
        let t = target.lowercased()
        guard !c.isEmpty, !t.isEmpty else { return 0 }
        if c == t {
            return 3 * band
        }
        let overlap = min(c.count, t.count)
        if overlap >= floor, c.contains(t) || t.contains(c) {
            return 2 * band + min(overlap, band - 1)
        }
        let shared = zip(c, t).prefix { $0 == $1 }.count
        return shared >= floor ? band + min(shared, band - 1) : 0
    }
}
