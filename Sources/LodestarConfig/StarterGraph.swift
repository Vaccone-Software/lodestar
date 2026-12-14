import Foundation

public enum StarterGraph {
    public struct Proposal: Equatable {
        public let letter: String
        public let app: String

        public init(letter: String, app: String) {
            self.letter = letter
            self.app = app
        }
    }

    static let uninteresting: Set<String> = [
        "lodestar", "finder", "system settings", "system preferences",
        "installer", "loginwindow", "dock", "systemuiserver", "controlcenter",
        "notificationcenter", "spotlight", "archive utility",
    ]

    public static func propose(running: [String], existing: GraphNode,
                               reserved: Set<String> = [], limit: Int = 5) -> [Proposal]
    {
        var taken = Set(existing.children.keys.map { $0.lowercased() })
        taken.formUnion(reserved.map { $0.lowercased() })
        let alreadyBound = Set(existing.leaves().map { $0.target.label.lowercased() })

        var proposals: [Proposal] = []
        for app in running {
            guard proposals.count < limit else { break }
            let name = app.trimmingCharacters(in: .whitespaces)
            let lowered = name.lowercased()
            guard !lowered.isEmpty, !uninteresting.contains(lowered),
                  !alreadyBound.contains(lowered),
                  let letter = freeLetter(for: lowered, taken: taken) else { continue }
            taken.insert(letter)
            proposals.append(Proposal(letter: letter, app: name))
        }
        return proposals
    }

    private static func freeLetter(for name: String, taken: Set<String>) -> String? {
        for character in name where character.isASCII && character.isLetter {
            let letter = String(character)
            if !taken.contains(letter) {
                return letter
            }
        }
        return nil
    }
}
