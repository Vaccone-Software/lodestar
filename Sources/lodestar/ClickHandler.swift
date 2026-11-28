import AppKit
import LodestarCore
import Stoic
import StoicTime

/// Links clicked in other apps, once Lodestar stands as the http handler.
///
/// The whole premise is invisibility: same browser, same window, same speed,
/// until a rule you wrote diverts one. So this is written for the boring case
/// first. A link that matches nothing is handed to your saved browser with no
/// arguments and no new instance, which is one Apple Event to an app that is
/// already running — about as cheap as an indirection gets. Only a matched
/// rule pays for a profile launch, and only because targeting a Chromium
/// profile needs a command line, which needs a process.
///
/// Three rules hold this path together, and each of them is load-bearing:
///
/// - **Never open a link without naming the app, and never name ourselves.**
///   An unnamed open goes back through LaunchServices, which hands the URL
///   straight back to us, forever. Naming ourselves is the same circuit with
///   an extra step, and it is the one that actually happened: a bad value in
///   `web.clicks.browser` (now `web.default`) had every clicked link handed to Lodestar, which
///   handed it to Lodestar, at eighty-seven laps a second, each lap stealing
///   the machine's focus, until the app was quit. `browserURL` refuses our
///   own id, and `ClickLoopGuard` catches whatever a future mistake invents.
/// - **Never touch the window model.** AX calls block on the target app's
///   event loop, so consulting the model would let one wedged app delay
///   somebody's link by seconds. Config and LaunchServices only.
/// - **Never place the window.** The web bar's opens are tiled because you
///   asked for them. A link someone sent you is not a request to rearrange
///   your layout.
final class ClickHandler {
    /// Rebuilt per link, so a config reload takes effect with nothing wired.
    var context: () -> WebContext = { WebContext() }
    /// Bundle id of the default browser (`web.default`): seeded from the one
    /// macOS had before Lodestar took over, and yours to change.
    var savedBrowser: () -> String = { "" }
    var flash: (String) -> Void = { _ in }
    /// Receiving a link at all is proof we hold the browser role. If nothing
    /// recorded that — someone picked Lodestar in System Settings rather than
    /// through the menu — this adopts it before the link is routed, so even
    /// the first one lands where your rules say.
    var adoptIfUnconfigured: () -> Void = {}
    /// The host and where it landed, for the observation layer. In-memory
    /// append only, so the never-block rule of this path holds.
    var observe: (_ host: String?, _ profile: String?) -> Void = { _, _ in }
    /// The link is on its way; decide what the screen does about it.
    ///
    /// Called only after the hand-off has been dispatched, and never on the
    /// way to it. Everything behind this closure touches the window model,
    /// which is the one thing this path may not wait on — so it does not:
    /// by the time this fires the URL is already the browser's problem.
    var arrived: (GraphTarget) -> Void = { _ in }

    /// Every macOS install has Safari, so the chain always ends somewhere.
    /// A link must never simply vanish.
    private static let lastResort = "com.apple.Safari"

    /// Symptom-side backstop for a hand-off that comes back to us.
    private var loopGuard = ClickLoopGuard()
    /// The app the last link went to, so a change is worth one log line.
    private var lastTarget: URL?

    func open(_ urls: [URL]) {
        for url in urls { open(url) }
    }

    private func open(_ url: URL) {
        var live = context()
        // Nothing recorded and no browser saved: never configured, rather than
        // deliberately stood down (which keeps its saved browser). Adopt, then
        // read again — the write applies the config synchronously.
        if !live.handlesClicks, savedBrowser().isEmpty {
            adoptIfUnconfigured()
            live = context()
        }
        switch ClickRouter.route(url.absoluteString, in: live) {
        case .passThrough:
            observe(url.host()?.lowercased(), nil)
            handOff(url)
        case .profile(let profile, _), .defaultProfile(let profile):
            observe(url.host()?.lowercased(),
                    "\(profile.browser.rawValue):\(profile.display)")
            // The same mechanism the web bar uses. For Chromium and Firefox
            // it costs a process launch the browser forwards and exits,
            // which is the price of naming a profile at all.
            // The completion comes at once for Chromium and Firefox, and
            // after the tab is typed into for Safari; either way on main.
            BrowserProfiles.openURL(url.absoluteString, in: profile) { [weak self] opened in
                guard let self else { return }
                if opened {
                    // A routed link never asked to be brought forward at
                    // all: `open -na` hands the URL to the running browser
                    // through its own singleton and exits, and whatever
                    // activation the launch was granted dies with the
                    // process that forwarded it. The hand-off path has
                    // always asked; this one never did, so a rule that
                    // matched used to be *less* likely to put the browser in
                    // front of you than one that did not.
                    //
                    // Off this turn of the loop, exactly like the hand-off's
                    // completion: `open(_:)` runs inside the URL Apple
                    // Event, and settling touches AX. Answering the event
                    // first is what keeps a wedged browser out of the
                    // link's way.
                    let arrived = self.arrived
                    DispatchQueue.main.async { arrived(.browserProfile(profile)) }
                } else {
                    // The profile is gone from the browser, or the browser
                    // would not take the page. The link still has to open,
                    // so it takes the ordinary road.
                    self.handOff(url)
                }
            }
        }
    }

    /// The ordinary road: your browser, the URL untouched, brought forward
    /// exactly as a click always did.
    private func handOff(_ url: URL) {
        guard let application = browserURL() else {
            // Nothing installed to hand it to at all. Say so rather than
            // swallowing a click.
            flash("✕ No browser to open that link\nChoose one in Settings, under Routing")
            Log.error("click", ["handoff": "no browser"])
            return
        }
        // Asked after the target is known, so a browser that is merely slow
        // to come forward is never the one blamed.
        guard loopGuard.admit(url.absoluteString,
                              at: Moment.now.date.timeIntervalSinceReferenceDate) else {
            flash("✕ That link keeps coming back to Lodestar\nChoose another browser in Settings, under Routing")
            Log.error("click", ["handoff": "refused, the same link kept returning",
                                "target": application.lastPathComponent])
            return
        }
        noteTarget(application)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // Named here rather than inside the completion: the app is known
        // now, and the completion runs on whatever queue AppKit hands it.
        let target = GraphTarget.app(application.deletingPathExtension().lastPathComponent)
        SystemEvents.open([url], withApplicationAt: application,
                                configuration: configuration) { [flash, arrived] _, error in
            guard let error else {
                // Only once the OS says the open took. Settling a link the
                // browser never received would move the screen for nothing.
                DispatchQueue.main.async { arrived(target) }
                return
            }
            flash("✕ That link would not open")
            // Domain and code only: the OS likes to render the document
            // into its localized description, and this log never carries
            // a URL.
            let failure = error as NSError
            Log.error("click", ["handoff-failed": "\(failure.domain) \(failure.code)"])
        }
    }

    private func browserURL() -> URL? {
        if let saved = ClickRouter.handoffBrowser(savedBrowser()),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved) {
            return url
        }
        // Nothing usable recorded. Either nobody ever saved a browser —
        // somebody picked Lodestar in System Settings rather than through the
        // menu, so the step that saves yours never ran — or what was saved
        // was us, which `handoffBrowser` declines to return. Ask the system
        // what else could have handled this.
        if let discovered = Self.discoverBrowser() { return discovered }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.lastResort)
    }

    /// Where links are actually going, said once and again on every change.
    ///
    /// Learned from a loop that ran for minutes with nothing in the log
    /// naming the app we were handing to — the single fact that would have
    /// ended the hunt in a sentence. The bundle is only read when the answer changes, which keeps
    /// it off the per-link path.
    private func noteTarget(_ application: URL) {
        guard application != lastTarget else { return }
        lastTarget = application
        Log.info("click", ["handoff-to": application.lastPathComponent,
                           "bundle": Bundle(url: application)?.bundleIdentifier ?? "?"])
    }

    /// The app that would have opened a link if Lodestar were not here:
    /// LaunchServices' own ranking of everything registered for https, minus
    /// ourselves. It is a guess — once we hold the role, the previous default
    /// is no longer distinguishable from any other candidate — so it is used
    /// to keep links working, and the boot check says so rather than leaving
    /// you to wonder where they went.
    static func discoverBrowser() -> URL? {
        guard let probe = URL(string: "https://example.com") else { return nil }
        let ours = Lodestar.bundleID
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).first {
            Bundle(url: $0)?.bundleIdentifier != ours
        }
    }

}
