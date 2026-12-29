import CoreGraphics

public enum PlacementAction: Equatable {
    case visit
    case replace
    case add
}

public enum Placement {
    public static func decide(beside: Bool,
                              memberOfDisplay: CGDirectDisplayID?,
                              activeDisplay: CGDirectDisplayID) -> PlacementAction
    {
        if beside {
            return .add
        }
        if let home = memberOfDisplay, home != activeDisplay {
            return .visit
        }
        return .replace
    }

    public static func places(among windows: [WindowModel.Window]) -> [WindowModel.Window] {
        let places = windows.filter { isPlace(subrole: $0.subrole) }
        return places.isEmpty ? windows : places
    }

    public static func isPlace(subrole: String?) -> Bool {
        subrole == nil || subrole == "AXStandardWindow"
    }

    public static func reorder(_ ordered: [CGWindowID],
                               move id: CGWindowID,
                               toDigit digit: Int) -> [CGWindowID]?
    {
        guard let from = ordered.firstIndex(of: id) else { return nil }
        let target: Int
        if digit == 9 {
            target = ordered.count - 1
        } else {
            guard digit >= 1, digit <= ordered.count else { return nil }
            target = digit - 1
        }
        guard target != from else { return nil }
        var result = ordered
        result.remove(at: from)
        result.insert(id, at: target)
        return result
    }
}
