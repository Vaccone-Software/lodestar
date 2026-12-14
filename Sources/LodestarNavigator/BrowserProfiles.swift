import AppKit
import Foundation
import LodestarConfig
import LodestarCore
import LodestarShell
import LodestarWindows
import Stoic
import StoicProcess
import Synchronization

package enum BrowserProfiles {
    package static var onChange: (() -> Void)?

    private static var listings: [Browser: ProfileListing] = [:]
    private static var lastState: [Browser: String] = [:]
    private static var refusedAt: [Browser: (asked: AnyClock.Instant, answer: ProfileListing)] = [:]
    private static let refusalPatience: Duration = .seconds(5)

    package static func access() -> [SettingsModel.BrowserAccess] {
        let found = InstalledBrowsers.shared.browsers
        return Browser.allCases.compactMap { browser in
            let installed = found.isEmpty
                ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil
                : found.contains { $0.bundleID == browser.bundleID }
            guard installed else { return nil }
            return SettingsModel.BrowserAccess(browser: browser, listing: listing(for: browser))
        }
    }

    package static func withBrowsers(_ context: WebContext) -> WebContext {
        var context = context
        let installed = InstalledBrowsers.shared.browsers
        context.installed = installed
        context.unreadable = Set(installed.compactMap(\.browser).filter {
            if case .profiles = listing(for: $0) {
                return false
            }
            return true
        })
        context.browserKeys = InstalledBrowsers.shared.browserKeys
        return context
    }

    package static func listing(for browser: Browser) -> ProfileListing {
        if let cached = listings[browser] {
            return cached
        }
        let now = Ambient.current.clock.now
        if let failed = refusedAt[browser], failed.asked.duration(to: now) < refusalPatience {
            return failed.answer
        }
        return remember(browser, readListing(browser), at: now)
    }

    private final class Prefetch: Sendable {
        let done = DispatchGroup()
        let asked: AnyClock.Instant
        let fresh: Bool
        let read = Mutex<[(Browser, ProfileListing)]>([])

        init(asked: AnyClock.Instant, fresh: Bool) {
            self.asked = asked
            self.fresh = fresh
        }
    }

    private static let reader = DispatchQueue(label: "lodestar.browser-profiles", qos: .userInitiated)
    private static var prefetching: Prefetch?

    package static func prefetch(fresh: Bool = false, then adopted: @escaping () -> Void = {}) {
        let now = Ambient.current.clock.now
        let wanted = Browser.allCases.filter { browser in
            browser.family != .safari && (fresh || listings[browser] == nil
                && refusedAt[browser].map { $0.asked.duration(to: now) >= refusalPatience } ?? true)
        }
        guard !wanted.isEmpty else { return adopted() }
        let fetch = Prefetch(asked: now, fresh: fresh)
        prefetching = fetch
        fetch.done.enter()
        reader.async {
            let read = wanted.map { ($0, readListing($0)) }
            fetch.read.withLock { $0 = read }
            fetch.done.leave()
            DispatchQueue.main.async {
                if adopt(fetch) {
                    adopted()
                }
            }
        }
    }

    @discardableResult
    package static func waitForPrefetch(upTo seconds: TimeInterval) -> Bool {
        guard let fetch = prefetching, fetch.done.wait(timeout: .now() + seconds) == .success else { return false }
        return adopt(fetch)
    }

    private static func adopt(_ fetch: Prefetch) -> Bool {
        guard prefetching === fetch else { return false }
        prefetching = nil
        for (browser, read) in fetch.read.withLock({ $0 }) where fetch.fresh || listings[browser] == nil {
            remember(browser, read, at: fetch.asked)
        }
        return true
    }

    @discardableResult
    private static func remember(_ browser: Browser, _ read: ProfileListing, at now: AnyClock.Instant) -> ProfileListing {
        if read.isTransient {
            refusedAt[browser] = (now, read)
        } else {
            refusedAt[browser] = nil
            if browser.family != .safari {
                listings[browser] = read
            }
        }
        note(browser, read)
        return read
    }

    package static func readSafariIfRunning() {
        SafariDriver.shared.refresh { note(.safari, SafariDriver.shared.listing()) }
    }

    private static func readListing(_ browser: Browser) -> ProfileListing {
        switch browser.family {
        case .chromium:
            guard let subpath = browser.localStateSubpath else { return .notInstalled }
            return .chromium(localState: Paths.userHome
                .appendingPathComponent("Library/Application Support/\(subpath)"))
        case .firefox:
            return FirefoxProfiles.listing(root: FirefoxProfiles.root(home: Paths.userHome, for: browser))
        case .safari:
            return SafariDriver.shared.listing()
        }
    }

    private static func note(_ browser: Browser, _ listing: ProfileListing) {
        let state: String = switch listing {
        case let .profiles(listed): "profiles \(listed.map(\.name).sorted())"
        default: listing.state
        }
        let previous = lastState.updateValue(state, forKey: browser)
        guard previous != state else { return }
        Log.info("\(browser.rawValue): \(state)")
        if previous != nil, let onChange {
            DispatchQueue.main.async { onChange() }
        }
    }

    private static var activation: NSObjectProtocol?

    package static func observeActivations() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            browserActivated(bundleID: app?.bundleIdentifier)
        }
    }

    static func browserActivated(bundleID: String?) {
        guard let browser = Browser(bundleID: bundleID) else { return }
        switch browser.family {
        case .safari:
            SafariDriver.shared.refresh { note(.safari, SafariDriver.shared.listing()) }
        case .chromium, .firefox:
            if listings[browser] == nil {
                _ = listing(for: browser)
            }
        }
    }

    private static func listed(_ profile: BrowserProfile) -> ListedProfile? {
        let wanted = profile.display.lowercased()
        return listing(for: profile.browser).profiles.first { $0.name.lowercased() == wanted }
    }

    static func locator(for profile: BrowserProfile) -> String? {
        listed(profile)?.locator
    }

    package static func knownDisplayNames(for browser: Browser) -> Set<String> {
        Set(listing(for: browser).profiles.map { $0.name.lowercased() })
    }

    package static func displayNames(for browser: Browser) -> [String] {
        listing(for: browser).profiles.map(\.name).sorted { $0.lowercased() < $1.lowercased() }
    }

    package static func detected() -> [BrowserProfile] {
        Browser.allCases.flatMap { browser in
            displayNames(for: browser).map { BrowserProfile(browser: browser, display: $0) }
        }
    }

    package static func matches(_ window: WindowModel.Window, _ profile: BrowserProfile) -> Bool {
        guard window.bundleID == profile.browser.bundleID else { return false }
        switch profile.browser.family {
        case .chromium:
            return profile.browser.windowMatches(title: window.title, profile: profile.display)
        case .safari:
            let names = displayNames(for: .safari)
            guard !names.isEmpty else {
                return window.title.lowercased().hasPrefix(profile.display.lowercased() + " — ")
            }
            return SafariProfiles.profile(ofTitle: window.title, among: names)?.lowercased()
                == profile.display.lowercased()
        case .firefox:
            guard let directory = locator(for: profile) else { return false }
            return FirefoxLocks.directory(of: window.pid, browser: profile.browser) == directory
        }
    }

    static func window(for profile: BrowserProfile, in model: WindowModel) -> WindowModel.Window? {
        let candidates = model.aliveWindows(bundleID: profile.browser.bundleID)
            .filter { matches($0, profile) }
        if let focused = model.focusedWindow, candidates.contains(where: { $0.id == focused.id }) {
            return focused
        }
        return WindowModel.mostCurrent(candidates)
    }

    static func openWindow(_ profile: BrowserProfile, completion: @escaping (Bool) -> Void) {
        open(profile, url: nil, completion: completion)
    }

    static func openURL(_ url: String, in profile: BrowserProfile, completion: @escaping (Bool) -> Void) {
        open(profile, url: url, completion: completion)
    }

    private static func open(_ profile: BrowserProfile, url: String?, completion: @escaping (Bool) -> Void) {
        let browser = profile.browser
        // A trashed browser leaves its profile list behind, so check the app still exists before opening.
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil else {
            Log.error("\(browser.rawValue): app is not installed")
            completion(false)
            return
        }
        guard let locator = browser.family == .safari ? profile.display : locator(for: profile) else {
            Log.error("\(browser.rawValue): no profile named '\(profile.display)' "
                + "(\(listing(for: browser).state))")
            completion(false)
            return
        }
        switch browser.family {
        case .chromium:
            var arguments = ["-na", browser.appName, "--args", "--profile-directory=\(locator)"]
            if let url {
                arguments.append(url)
            }
            reader.async {
                let ok = launch(browser, arguments)
                DispatchQueue.main.async { completion(ok) }
            }
        case .firefox:
            // Never -P (opens Firefox's profile chooser) nor -no-remote (breaks the hand-off to a running instance).
            var arguments = ["-na", browser.appName, "--args", "--profile", locator]
            arguments += url.map { [$0] } ?? ["--new-window", "about:newtab"]
            reader.async {
                let ok = launch(browser, arguments)
                DispatchQueue.main.async { completion(ok) }
            }
        case .safari:
            SafariDriver.shared.open(profile: profile.display, url: url, completion: completion)
        }
    }

    private static func launch(_ browser: Browser, _ arguments: [String]) -> Bool {
        do {
            try SystemEvents.start(Programs.quiet("/usr/bin/open", arguments), timeout: .seconds(30),
                                   what: "\(browser.rawValue): open")
            return true
        } catch {
            Log.error("\(browser.rawValue): open failed: \(error)")
            return false
        }
    }
}

/// Firefox titles do not reliably name the profile; the lock it holds does (a starting process holds a temp lock).
/// Remembered by pid and start time, because macOS hands a pid out again.
package enum FirefoxLocks {
    private static var held: [pid_t: (started: Int64, directory: String)] = [:]
    private static var missed: [pid_t: AnyClock.Instant] = [:]
    private static let missPatience: Duration = .seconds(2)

    package static func forget() {
        held = [:]
        missed = [:]
    }

    static func directory(of pid: pid_t, browser: Browser) -> String? {
        let started = SystemProcesses().identity(of: pid)?.started
        if let hit = held[pid], hit.started == started {
            return hit.directory
        }
        let now = Ambient.current.clock.now
        if let at = missed[pid], at.duration(to: now) < missPatience {
            return nil
        }
        let known = Set(BrowserProfiles.listing(for: browser).profiles.map(\.locator))
        guard !known.isEmpty,
              let directory = FirefoxProfiles.profileDirectory(lockPaths: FirefoxProfiles.lockPaths(pid: pid),
                                                               known: known)
        else {
            missed[pid] = now
            return nil
        }
        missed[pid] = nil
        if let started {
            held[pid] = (started, directory)
        }
        return directory
    }
}
