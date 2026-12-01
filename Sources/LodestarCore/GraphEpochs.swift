import Foundation

public enum GraphEpochs {
    public struct Change: Equatable {
        public let address: [String]
        public let change: String
        public let to: [String]?

        public init(address: [String], change: String, to: [String]? = nil) {
            self.address = address
            self.change = change
            self.to = to
        }
    }

    public static func diff(old: [String: String], new: [String: String]) -> [Change] {
        var out: [Change] = []
        for key in new.keys.sorted() {
            if old[key] == nil {
                out.append(Change(address: letters(key), change: "added"))
            } else if old[key] != new[key] {
                out.append(Change(address: letters(key), change: "retargeted"))
            }
        }
        let removed = old.filter { new[$0.key] == nil }
        for key in removed.keys.sorted() {
            out.append(Change(address: letters(key), change: "removed"))
        }
        var addedByLabel: [String: [String]] = [:]
        for (key, label) in new where old[key] == nil {
            addedByLabel[label, default: []].append(key)
        }
        var removedByLabel: [String: [String]] = [:]
        for (key, label) in removed {
            removedByLabel[label, default: []].append(key)
        }
        for key in removed.keys.sorted() {
            let label = removed[key]!
            guard removedByLabel[label]?.count == 1,
                  let to = addedByLabel[label], to.count == 1 else { continue }
            out.append(Change(address: letters(key), change: "moved", to: letters(to[0])))
        }
        return out
    }

    static func letters(_ key: String) -> [String] {
        key.split(separator: " ").map(String.init)
    }
}
