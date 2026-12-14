import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell
import Stoic
import StoicTime

package final class ClickHandler {
    package init() {}

    package var context: () -> WebContext = { WebContext() }
    package var savedBrowser: () -> String = { "" }
    package var flash: (String) -> Void = { _ in }
    package var adoptIfUnconfigured: () -> Void = {}
    package var observe: (_ host: String?, _ profile: String?) -> Void = { _, _ in }
    package var arrived: (GraphTarget) -> Void = { _ in }

    private static let lastResort = "com.apple.Safari"

    private var loopGuard = ClickLoopGuard()
    private var lastTarget: URL?

    package func open(_ urls: [URL]) {
        for url in urls {
            open(url)
        }
    }

    private func open(_ url: URL) {
        var live = context()
        if !live.handlesClicks, savedBrowser().isEmpty {
            adoptIfUnconfigured()
            live = context()
        }
        switch ClickRouter.route(url.absoluteString, in: live) {
        case .passThrough:
            observe(url.host()?.lowercased(), nil)
            handOff(url)
        case let .profile(profile, _), let .defaultProfile(profile):
            observe(url.host()?.lowercased(),
                    "\(profile.browser.rawValue):\(profile.display)")
            BrowserProfiles.openURL(url.absoluteString, in: profile) { [weak self] opened in
                guard let self else { return }
                if opened {
                    let arrived = arrived
                    DispatchQueue.main.async { arrived(.browserProfile(profile)) }
                } else {
                    handOff(url)
                }
            }
        }
    }

    private func handOff(_ url: URL) {
        guard let application = browserURL() else {
            flash("✕ No browser to open that link\nChoose one in Settings, under Routing")
            Log.error("click", ["handoff": "no browser"])
            return
        }
        guard loopGuard.admit(url.absoluteString,
                              at: Moment.now.date.timeIntervalSinceReferenceDate)
        else {
            flash("✕ That link keeps coming back to Lodestar\nChoose another browser in Settings, under Routing")
            Log.error("click", ["handoff": "refused, the same link kept returning",
                                "target": application.lastPathComponent])
            return
        }
        noteTarget(application)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let target = GraphTarget.app(application.deletingPathExtension().lastPathComponent)
        SystemEvents.open([url], withApplicationAt: application,
                          configuration: configuration)
        { [flash, arrived] _, error in
            guard let error else {
                DispatchQueue.main.async { arrived(target) }
                return
            }
            flash("✕ That link would not open")
            // Log the error's domain and code only: its localizedDescription can embed the URL.
            let failure = error as NSError
            Log.error("click", ["handoff-failed": "\(failure.domain) \(failure.code)"])
        }
    }

    private func browserURL() -> URL? {
        if let saved = ClickRouter.handoffBrowser(savedBrowser()),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved)
        {
            return url
        }
        if let discovered = Self.discoverBrowser() {
            return discovered
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.lastResort)
    }

    private func noteTarget(_ application: URL) {
        guard application != lastTarget else { return }
        lastTarget = application
        Log.info("click", ["handoff-to": application.lastPathComponent,
                           "bundle": Bundle(url: application)?.bundleIdentifier ?? "?"])
    }

    package static func discoverBrowser() -> URL? {
        guard let probe = URL(string: "https://example.com") else { return nil }
        let ours = Lodestar.bundleID
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).first {
            Bundle(url: $0)?.bundleIdentifier != ours
        }
    }
}
