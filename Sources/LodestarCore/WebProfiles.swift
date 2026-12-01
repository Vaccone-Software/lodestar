import Foundation

/// Which profile a web destination opens in, and — just as important — what
/// decided that. A surface showing only the answer leaves you unable to tell
/// a choice you made from something inferred, and only one of those can
/// change tomorrow.
public struct ProfileResolution: Equatable {
    /// What decided it, in precedence order.
    public enum Source: Equatable {
        /// Chosen in Ask's Open in, for this one open.
        case chosen
        /// The link carries a pinned profile.
        case pinned
        /// A rule matched, and this is the pattern that did it.
        case route(String)
        /// `web.default` names a profile.
        case defaultProfile
        /// The profile of the browser window you were in last: in the
        /// default browser, when one is chosen.
        case recent
        /// Nothing to go on: no rules, no fallback, no browser open.
        case none

        /// One word, for a chip.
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

        /// Chosen (a pin, a rule) cannot change tomorrow; inferred (the
        /// default, the browser you were in last, nothing open) can.
        public var isInferred: Bool {
            switch self {
            case .chosen, .pinned, .route: return false
            case .defaultProfile, .recent, .none: return true
            }
        }

        /// The same answer with room to say which rule — for the line that
        /// explains rather than labels.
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

        /// The pattern that matched, when a rule is what decided this.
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

/// Where a destination opens: a profile, or a browser with none to choose,
/// which is handed the link as it is.
public enum WebDestination: Equatable {
    case profile(ProfileResolution)
    case app(bundleID: String, name: String)

    /// The words a chip shows for it.
    public var label: String {
        switch self {
        case .profile(let resolution): return resolution.profile.display
        case .app(_, let name): return name
        }
    }
}

/// Everything the web bar's resolution and its ⌘K card need from the config,
/// gathered explicitly. Smaller than `Config`, and buildable in a test
/// without a config file.
public struct WebContext {
    public let links: [Config.WebLink]
    public let routes: [String: String]
    /// Canonical reference (`brave:xonar`) → profile: everything the
    /// config references plus everything the machine has.
    public let profiles: [String: BrowserProfile]
    /// `web.default`.
    public let defaultBrowser: DefaultBrowser
    /// The profile of the most recently focused browser window, if any —
    /// the default browser's, when one is chosen.
    public let mostRecent: BrowserProfile?
    /// Whether clicked links are ours to route at all.
    public let handlesClicks: Bool
    /// The browsers on this Mac (`InstalledBrowser`), for Open in and for a
    /// default that is a browser with no profiles to read.
    public var installed: [InstalledBrowser] = []
    /// Browsers whose profiles cannot be read right now (macOS keeps them
    /// from Lodestar, or Safari has not been seen): opened as they are.
    public var unreadable: Set<Browser> = []
    /// Each browser's key on this Mac, by bundle id (`BrowserKeys`).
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

    /// Canonical references, sorted — the digit list's order, stable
    /// across opens.
    public var profileKeys: [String] { profiles.keys.sorted() }

    /// Where a destination opens. A pin, a rule or a chosen default profile
    /// names a profile, always. Otherwise the default browser decides: one
    /// whose profiles Lodestar reads gives the profile you were last in, one
    /// it cannot read (another browser, or one macOS keeps from Lodestar) is
    /// handed the link as it is, rather than guessing a profile it may not
    /// have.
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

    /// A browser's name as this Mac shows it.
    public func appName(_ bundleID: String) -> String {
        if let browser = Browser(bundleID: bundleID) { return browser.label }
        return installed.first { $0.bundleID == bundleID }?.name ?? bundleID
    }

    /// The profile a destination opens in: explicit pin, then rules (longest
    /// substring match), then the default profile, then the one you were
    /// last in (in the default browser, when one is chosen). The last resort
    /// is a profile of the default browser, then any known profile, so a
    /// destination always has somewhere to go.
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
