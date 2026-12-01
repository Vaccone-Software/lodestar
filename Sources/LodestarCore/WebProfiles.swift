import Foundation

public struct ProfileResolution: Equatable {
    public enum Source: Equatable {
        case chosen
        case pinned
        case route(String)
        case defaultProfile
        case recent
        case none

        public var label: String {
            switch self {
            case .chosen: return "chosen"
            case .pinned: return "pinned"
            case .route: return "route"
            case .defaultProfile: return "default"
            case .recent: return "last used"
            case .none: return "inferred"
            }
        }

        public var isInferred: Bool {
            switch self {
            case .chosen, .pinned, .route: return false
            case .defaultProfile, .recent, .none: return true
            }
        }

        public var phrase: String {
            switch self {
            case .chosen: return "chosen for this open"
            case .pinned: return "pinned"
            case .route(let pattern): return "matched \(pattern)"
            case .defaultProfile: return "your default"
            case .recent: return "last used"
            case .none: return "default"
            }
        }

        public var routePattern: String? {
            if case .route(let pattern) = self { return pattern }
            return nil
        }
    }

    public let profile: BrowserProfile
    public let source: Source

    public init(profile: BrowserProfile, source: Source) {
        self.profile = profile
        self.source = source
    }
}

public enum WebDestination: Equatable {
    case profile(ProfileResolution)
    case app(bundleID: String, name: String)

    public var label: String {
        switch self {
        case .profile(let resolution): return resolution.profile.display
        case .app(_, let name): return name
        }
    }
}

public struct WebContext {
    public let links: [Config.WebLink]
    public let routes: [String: String]
    public let profiles: [String: BrowserProfile]
    public let defaultBrowser: DefaultBrowser
    public let mostRecent: BrowserProfile?
    public let handlesClicks: Bool
    public var installed: [InstalledBrowser] = []
    public var unreadable: Set<Browser> = []
    public var browserKeys: [String: Character] = [:]

    public init(links: [Config.WebLink] = [], routes: [String: String] = [:],
                profiles: [String: BrowserProfile] = [:], defaultBrowser: DefaultBrowser = .unset,
                mostRecent: BrowserProfile? = nil, handlesClicks: Bool = false) {
        self.links = links
        self.routes = routes
        self.profiles = profiles
        self.defaultBrowser = defaultBrowser
        self.mostRecent = mostRecent
        self.handlesClicks = handlesClicks
    }

    public init(config: Config, mostRecent: BrowserProfile?) {
        self.init(links: config.webLinks, routes: config.webRoutes,
                  profiles: config.browserProfiles, defaultBrowser: config.webDefault,
                  mostRecent: mostRecent, handlesClicks: config.webHandleClicks)
    }

    public var profileKeys: [String] { profiles.keys.sorted() }

    public func destination(pinned: String?, routedOn text: String) -> WebDestination {
        let resolved = resolve(pinned: pinned, routedOn: text)
        switch resolved.source {
        case .chosen, .pinned, .route, .defaultProfile:
            return .profile(resolved)
        case .recent, .none:
            break
        }
        switch defaultBrowser {
        case .app(let bundleID):
            return .app(bundleID: bundleID, name: appName(bundleID))
        case .browser(let browser, nil) where unreadable.contains(browser):
            return .app(bundleID: browser.bundleID, name: browser.label)
        default:
            return .profile(resolved)
        }
    }

    public func appName(_ bundleID: String) -> String {
        if let browser = Browser(bundleID: bundleID) { return browser.label }
        return installed.first { $0.bundleID == bundleID }?.name ?? bundleID
    }

    public func resolve(pinned: String?, routedOn text: String) -> ProfileResolution {
        if let pinned, let profile = profiles[pinned] {
            return ProfileResolution(profile: profile, source: .pinned)
        }
        if let pattern = WebRouting.routePattern(text, routes: routes),
           let key = routes[pattern], let profile = profiles[key] {
            return ProfileResolution(profile: profile, source: .route(pattern))
        }
        if let key = defaultBrowser.profileKey, let profile = profiles[key] {
            return ProfileResolution(profile: profile, source: .defaultProfile)
        }
        if let recent = mostRecent, defaultBrowser.browser.map({ $0 == recent.browser }) ?? true {
            return ProfileResolution(profile: recent, source: .recent)
        }
        let candidates = profiles.values.filter { profile in defaultBrowser.browser.map { $0 == profile.browser } ?? true }
        let any = (candidates.isEmpty ? Array(profiles.values) : candidates).min { $0.display < $1.display }
            ?? BrowserProfile(browser: defaultBrowser.browser ?? .brave, display: "Default")
        return ProfileResolution(profile: any, source: .none)
    }
}
