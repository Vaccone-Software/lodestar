import Foundation
import LodestarCore

public enum ClickRoute: Equatable {
    case passThrough
    case profile(BrowserProfile, pattern: String)
    case defaultProfile(BrowserProfile)
}

public enum ClickRouter {
    public static func route(_ url: String, in context: WebContext) -> ClickRoute {
        guard context.handlesClicks else { return .passThrough }
        let lowered = url.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else {
            return .passThrough
        }
        guard let pattern = WebRouting.routePattern(url, routes: context.routes),
              let key = context.routes[pattern]
        else {
            if let key = context.defaultBrowser.profileKey, let profile = context.profiles[key] {
                return .defaultProfile(profile)
            }
            return .passThrough
        }
        guard let profile = context.profiles[key] else { return .passThrough }
        return .profile(profile, pattern: pattern)
    }

    public static func selfCheck() -> Bool {
        let profile = BrowserProfile(browser: .brave, display: "Self Check")
        let live = WebContext(routes: ["selfcheck.invalid": "probe"],
                              profiles: ["probe": profile], handlesClicks: true)
        guard route("https://selfcheck.invalid/x", in: live)
            == .profile(profile, pattern: "selfcheck.invalid"),
            route("https://elsewhere.invalid", in: live) == .passThrough else { return false }
        let standingDown = WebContext(routes: ["selfcheck.invalid": "probe"],
                                      profiles: ["probe": profile], handlesClicks: false)
        guard route("https://selfcheck.invalid/x", in: standingDown) == .passThrough else {
            return false
        }
        return handoffBrowser(Lodestar.bundleID) == nil
    }

    public static func handoffBrowser(_ saved: String) -> String? {
        guard !saved.isEmpty, saved != Lodestar.bundleID else { return nil }
        return saved
    }
}

public struct ClickLoopGuard {
    public static let window: TimeInterval = 10
    public static let limit = 20

    private var spent: [String: (count: Int, last: TimeInterval)] = [:]

    public init() {}

    public mutating func admit(_ url: String, at now: TimeInterval) -> Bool {
        spent = spent.filter { now - $0.value.last < Self.window }
        let count = (spent[url]?.count ?? 0) + 1
        spent[url] = (count, now)
        return count <= Self.limit
    }

    public var tracked: Int {
        spent.count
    }
}
