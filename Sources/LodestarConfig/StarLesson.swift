public struct StarLesson: Codable, Equatable, Sendable {
    public static let mostShown = 6
    public static let enoughAnswers = 3

    public private(set) var shown = 0
    public private(set) var answered = 0

    public init() {}

    public var isDue: Bool {
        shown < Self.mostShown && answered < Self.enoughAnswers
    }

    public mutating func noteShown() {
        shown += 1
    }

    public mutating func noteAnswered() {
        answered += 1
    }

    public static func words(for trigger: Config.Trigger) -> String {
        switch trigger {
        case .rightCommand: "This is the right Command key"
        case .leftCommand: "This is the left Command key"
        }
    }
}
