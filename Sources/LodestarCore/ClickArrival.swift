import CoreGraphics

public enum ClickArrival: Equatable, Sendable {
    case place
    case chip
    case nothing
}

public enum ClickArrivalRule {
    public static let quietMembers = 1

    public static func decide(browserHome: CGDirectDisplayID?,
                              activeDisplay: CGDirectDisplayID,
                              membersOnActiveDisplay: Int) -> ClickArrival
    {
        if browserHome == activeDisplay {
            return .nothing
        }
        if browserHome != nil {
            return .place
        }
        return membersOnActiveDisplay <= quietMembers ? .place : .chip
    }
}
