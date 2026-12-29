import AppKit
import LodestarConfig
import LodestarCore
import LodestarDraft
import LodestarEngine
import LodestarNavigator
import LodestarRecords
import LodestarWindows

struct ControlVerbs {
    let actions: Actions
    let appIndex: AppIndex
    let model: WindowModel
    let layout: LayoutController
    let parking: ParkingLot
    let config: () -> Config
    let mostRecentProfile: () -> BrowserProfile?
    let presenting: () -> Bool
    let draft: () -> DraftController?

    static let isDevelopmentBuild: Bool = {
        #if DEBUG
            true
        #else
            false
        #endif
    }()

    static func drivesDraft(developmentBuild: Bool = isDevelopmentBuild,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool
    {
        developmentBuild || environment["LODESTAR_CONTROL_DRAFT"] == "1"
    }

    func run(_ arguments: [String]) -> [String: Any] {
        switch ControlParse.parse(arguments) {
        case let .failure(problem):
            ["ok": false, "error": problem.message]
        case let .success(verb):
            perform(verb)
        }
    }

    private func perform(_ verb: ControlVerb) -> [String: Any] {
        switch verb {
        case let .go(query, beside):
            go(query: query, beside: beside)
        case let .web(url, profile):
            openWeb(url: url, profileKey: profile)
        case let .layout(which):
            runLayout(which)
        case let .breath(which):
            runBreath(which)
        case .state:
            ["ok": true, "result": worldState()]
        case let .draft(which):
            runDraft(which)
        case .transcribe:
            ["ok": false, "error": "transcribe is answered when it has been heard"]
        }
    }

    private func runDraft(_ verb: DraftVerb) -> [String: Any] {
        guard Self.drivesDraft() else {
            return ["ok": false, "error": "draft answers only in a development build, or one started with LODESTAR_CONTROL_DRAFT=1"]
        }
        guard let draft = draft() else { return ["ok": false, "error": "the draft is not wired"] }
        switch verb {
        case let .open(door):
            draft.open(door: door)
        case .close:
            draft.cancel(reason: "control")
        case .commit:
            draft.commit()
        case .state:
            break
        case let .type(text):
            for character in text {
                guard let press = Self.press(for: character) else {
                    return ["ok": false, "error": "no key types '\(character)'"]
                }
                _ = draft.handleKey(press.key, shift: press.shift, command: false, option: false, control: false)
            }
        case let .key(name, shift):
            guard Keys.isValidName(name) || ["return", "escape", "delete", "space", "tab", "left", "right", "up", "down"].contains(name) else {
                return ["ok": false, "error": "unknown key '\(name)'"]
            }
            _ = draft.handleKey(name, shift: shift, command: false, option: false, control: false)
        case let .audio(path):
            guard draft.isOpen else { return ["ok": false, "error": "the draft is not open"] }
            guard draft.feedAudio(path: path) else { return ["ok": false, "error": "no session to feed"] }
        }
        return ["ok": true, "result": draft.state]
    }

    private static let presses: [Character: (key: String, shift: Bool)] = {
        var out: [Character: (key: String, shift: Bool)] = [:]
        for name in Keys.codes.keys {
            for shift in [false, true] {
                if let produced = Keys.character(for: name, shift: shift), let c = produced.first,
                   produced.count == 1, out[c] == nil
                {
                    out[c] = (name, shift)
                }
            }
        }
        out["\n"] = ("return", true)
        out[" "] = ("space", false)
        return out
    }()

    private static func press(for character: Character) -> (key: String, shift: Bool)? {
        presses[character]
    }

    private func go(query: [String], beside: Bool) -> [String: Any] {
        if let letters = ControlParse.address(query) {
            switch config().graph.resolve(letters) {
            case let .leaf(target):
                actions.summon(target, beside: beside, via: .other)
                return ["ok": true, "message": "→ \(target.label)",
                        "result": ["kind": "chain", "target": target.label]]
            case let .deeper(node):
                let next = node.children.keys.sorted().joined(separator: " ")
                return ["ok": false,
                        "error": "'\(letters.joined())' is a branch, not a destination"
                            + (next.isEmpty ? "" : " — try one of: \(next)")]
            case .miss:
                break
            }
        }
        let name = query.joined(separator: " ")
        guard let entry = appIndex.entry(named: name) else {
            return ["ok": false, "error": "no chain or app matches '\(name)'"]
        }
        actions.summon(.app(entry.name), beside: beside, via: .other)
        return ["ok": true, "message": "→ \(entry.name)",
                "result": ["kind": "app", "target": entry.name]]
    }

    private func openWeb(url: String, profileKey: String?) -> [String: Any] {
        let target = WebRouting.normalize(url)
        let profile: BrowserProfile
        let decider: String
        if let profileKey {
            guard let named = config().browserProfiles[profileKey.lowercased()] else {
                let known = config().browserProfiles.keys.sorted().joined(separator: ", ")
                return ["ok": false, "error": "no profile '\(profileKey)'"
                    + (known.isEmpty ? "" : " — known: \(known)")]
            }
            profile = named
            decider = "asked"
        } else {
            let context = BrowserProfiles.withBrowsers(WebContext(config: config(), mostRecent: mostRecentProfile()))
            switch context.destination(pinned: nil, routedOn: target) {
            case let .profile(resolved):
                profile = resolved.profile
                decider = resolved.source.label
            case let .app(bundleID, name):
                actions.openWeb(url: target, app: bundleID, name: name, beside: false, row: "control")
                return ["ok": true, "message": "→ \(name)",
                        "result": ["app": bundleID, "decider": "default"]]
            }
        }
        actions.openWeb(url: target, profile: profile, beside: false, row: "control")
        return ["ok": true, "message": "→ \(profile.browser.label) · \(profile.display)",
                "result": ["profile": profile.reference, "decider": decider]]
    }

    private func runLayout(_ which: LayoutVerb) -> [String: Any] {
        let did: String
        switch which {
        case .undo:
            actions.undoLayout(); did = "undo"
        case .redo:
            actions.redoLayout(); did = "redo"
        case .flip:
            actions.flipOrientation(); did = "flip"
        case let .fill(beside):
            actions.maximizeFocused(beside: beside); did = beside ? "fill beside" : "fill"
        case let .index(digit):
            actions.indexJump(digit); did = "index \(digit)"
        }
        return ["ok": true, "message": "✓ \(did)", "result": worldState()]
    }

    private func runBreath(_ which: BreathVerb) -> [String: Any] {
        let step: ChainStep
        let letters: [String]
        let begun: String
        let incomplete: String
        switch which {
        case let .go(chain):
            letters = chain
            step = actions.breathChain(chain)
            begun = "restoring"
            incomplete = "no breath at"
        case let .save(chain):
            letters = chain
            step = actions.bindBreath(chain)
            begun = "saving"
            incomplete = "not a complete address for"
        case let .delete(chain):
            letters = chain
            step = actions.deleteBreathStep(chain)
            begun = "deleting"
            incomplete = "a prefix of longer breath addresses, not a breath:"
        }
        let address = letters.joined()
        switch step {
        case let .done(flash):
            return ["ok": true, "message": flash ?? "◎ \(begun) breath \(address)",
                    "result": ["address": address, "started": true]]
        case let .failed(flash):
            return ["ok": false, "error": flash]
        case .continuing:
            return ["ok": false, "error": "\(incomplete) \(address)"]
        }
    }

    private func worldState() -> [String: Any] {
        let active = layout.activeDisplay()
        func describe(_ id: CGWindowID) -> [String: Any]? {
            guard let window = model.window(id) else { return nil }
            return ["id": Int(window.id), "app": window.appName, "title": window.title,
                    "minimized": window.isMinimized]
        }
        let displays: [[String: Any]] = Displays.ordered().map { display in
            let members = layout.members(on: display.id).compactMap(describe)
            return ["id": Int(display.id),
                    "active": display.id == active?.id,
                    "orientation": layout.orientation(on: display.id).rawValue,
                    "members": members]
        }
        var state: [String: Any] = [
            "version": Lodestar.version,
            "displays": displays,
            "parked": parking.snapshot().keys.sorted().compactMap(describe),
            "presenting": presenting(),
        ]
        if let focused = model.focusedWindow, let described = describe(focused.id) {
            state["focused"] = described
        }
        return state
    }
}
