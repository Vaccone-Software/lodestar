import Foundation

public enum BrowserFamily: Equatable, Sendable {
    case chromium
    case safari
    case firefox
}

public enum Browser: String, CaseIterable, Equatable, Sendable {
    case brave, chrome, edge, safari, firefox, zen

    public var family: BrowserFamily {
        switch self {
        case .brave, .chrome, .edge: .chromium
        case .safari: .safari
        case .firefox, .zen: .firefox
        }
    }

    public init?(bundleID: String?) {
        guard let bundleID, let browser = Browser.allCases.first(where: { $0.bundleID == bundleID }) else {
            return nil
        }
        self = browser
    }

    public var appName: String {
        switch self {
        case .brave: "Brave Browser"
        case .chrome: "Google Chrome"
        case .edge: "Microsoft Edge"
        case .safari: "Safari"
        case .firefox: "Firefox"
        case .zen: "Zen"
        }
    }

    public var bundleID: String {
        switch self {
        case .brave: "com.brave.Browser"
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        case .safari: "com.apple.Safari"
        case .firefox: "org.mozilla.firefox"
        case .zen: "app.zen-browser.zen"
        }
    }

    var titleName: String? {
        switch self {
        case .brave: "Brave"
        case .chrome: "Google Chrome"
        case .edge: "Microsoft Edge"
        case .safari, .firefox, .zen: nil
        }
    }

    public var label: String {
        switch self {
        case .brave: "Brave"
        case .chrome: "Chrome"
        case .edge: "Edge"
        case .safari: "Safari"
        case .firefox: "Firefox"
        case .zen: "Zen"
        }
    }

    public var localStateSubpath: String? {
        switch self {
        case .brave: "BraveSoftware/Brave-Browser/Local State"
        case .chrome: "Google/Chrome/Local State"
        case .edge: "Microsoft Edge/Local State"
        case .safari, .firefox, .zen: nil
        }
    }

    public var geckoRoot: String? {
        switch self {
        case .firefox: "Firefox"
        case .zen: "zen"
        case .brave, .chrome, .edge, .safari: nil
        }
    }

    public func windowMatches(title: String, profile: String) -> Bool {
        guard let titleName else { return false }
        let lowered = title.lowercased()
        let suffix = "\(titleName.lowercased()) - \(profile.lowercased())"
        return lowered.hasSuffix("- \(suffix)") || lowered == suffix
    }

    public static func profileDirectories(fromLocalState data: Data) -> [String: String] {
        var directories: [String: String] = [:]
        for (name, directory) in localStateEntries(data) {
            directories[name.lowercased()] = directory
        }
        return directories
    }

    public static func profileNames(fromLocalState data: Data) -> [String] {
        localStateEntries(data).map(\.name)
    }

    static func localStateEntries(_ data: Data) -> [(name: String, directory: String)] {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            return []
        }
        guard let object = json as? [String: Any],
              let profile = object["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }
        return cache.compactMap { directory, info in
            guard let name = (info as? [String: Any])?["name"] as? String else { return nil }
            return (name, directory)
        }
    }
}

public struct BrowserProfile: Equatable {
    public let browser: Browser
    public let display: String

    public init(browser: Browser, display: String) {
        self.browser = browser
        self.display = display
    }

    public var reference: String {
        "\(browser.rawValue):\(display)"
    }

    public var canonical: String {
        reference.lowercased()
    }

    public static func parse(reference raw: String) -> BrowserProfile? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        for browser in Browser.allCases
            where trimmed.lowercased().hasPrefix("\(browser.rawValue):")
        {
            let name = String(trimmed.dropFirst(browser.rawValue.count + 1))
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return BrowserProfile(browser: browser, display: name)
        }
        return nil
    }
}

public struct ListedProfile: Equatable, Sendable {
    public let name: String
    public let locator: String

    public init(name: String, locator: String) {
        self.name = name
        self.locator = locator
    }
}

public enum ProfileListing: Equatable, Sendable {
    case profiles([ListedProfile])
    case notInstalled
    case refused
    case notSeen
    case unreadable(String)

    public var profiles: [ListedProfile] {
        if case let .profiles(listed) = self {
            return listed
        }
        return []
    }

    public var isTransient: Bool {
        switch self {
        case .refused, .unreadable: true
        default: false
        }
    }

    public var state: String {
        switch self {
        case let .profiles(listed): "\(listed.count) profiles"
        case .notInstalled: "not installed"
        case .refused: "refused"
        case .notSeen: "not seen"
        case let .unreadable(reason): "unreadable: \(reason)"
        }
    }

    public static func failure(_ error: Error) -> ProfileListing {
        let ns = error as NSError
        if let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError), posix.domain == NSPOSIXErrorDomain {
            return failure(errno: Int32(posix.code), describing: error)
        }
        if ns.domain == NSPOSIXErrorDomain {
            return failure(errno: Int32(ns.code), describing: error)
        }
        if ns.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: ns.code) {
            case .fileReadNoPermission: return .refused
            case .fileReadNoSuchFile, .fileNoSuchFile: return .notInstalled
            default: break
            }
        }
        return .unreadable("\(ns.domain) \(ns.code)")
    }

    public static func failure(errno code: Int32, describing error: Error? = nil) -> ProfileListing {
        switch code {
        case EPERM, EACCES: .refused
        case ENOENT, ENOTDIR: .notInstalled
        default: .unreadable(error.map { "\($0)" } ?? "errno \(code)")
        }
    }

    public static func chromium(localState url: URL) -> ProfileListing {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return failure(error)
        }
        return .profiles(Browser.localStateEntries(data)
            .map { ListedProfile(name: $0.name, locator: $0.directory) })
    }
}

public enum DefaultBrowser: Equatable, Sendable {
    case unset
    case browser(Browser, profileKey: String?)
    case app(bundleID: String)

    public var bundleID: String {
        switch self {
        case .unset: ""
        case let .browser(browser, _): browser.bundleID
        case let .app(bundleID): bundleID
        }
    }

    public var browser: Browser? {
        if case let .browser(browser, _) = self {
            return browser
        }
        return nil
    }

    public var profileKey: String? {
        if case let .browser(_, key) = self {
            return key
        }
        return nil
    }

    public func written(display: String? = nil) -> String {
        switch self {
        case .unset: return ""
        case .browser(let browser, nil): return browser.rawValue
        case let .browser(browser, key?):
            let name = display ?? BrowserProfile.parse(reference: key)?.display ?? ""
            return "\(browser.rawValue):\(name)"
        case let .app(bundleID): return bundleID
        }
    }

    public static func parse(_ raw: String, problems: inout [String]) -> DefaultBrowser {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .unset }
        if text.contains(":") {
            guard let profile = BrowserProfile.parse(reference: text) else {
                problems.append("web.default '\(text)' is not browser:name — write it like brave:Work")
                return .unset
            }
            return .browser(profile.browser, profileKey: profile.canonical)
        }
        if let browser = Browser(rawValue: text.lowercased()) ?? Browser(bundleID: text) {
            return .browser(browser, profileKey: nil)
        }
        if text == Lodestar.bundleID {
            problems.append("web.default names Lodestar itself — a clicked link would be handed straight back to us, forever; set it to your browser")
            return .unset
        }
        guard text.contains(".") else {
            problems.append("web.default '\(text)' is not a browser — write brave, safari, firefox, zen, chrome or edge, a profile like brave:Work, or a bundle id")
            return .unset
        }
        return .app(bundleID: text)
    }
}
