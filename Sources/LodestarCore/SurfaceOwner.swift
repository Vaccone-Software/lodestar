import Foundation

public enum SurfaceOwner: Equatable, Sendable {
    case none
    case guide
    case flash
    case coach
}

public enum Surface {
    public static func displacesCoach(from previous: SurfaceOwner,
                                      to next: SurfaceOwner) -> Bool
    {
        previous == .coach && next != .coach
    }
}
