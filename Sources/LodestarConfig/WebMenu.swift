import Foundation
import LodestarCore

public struct WebMenu {
    public enum RowKind: Equatable {
        case link
        case domain
        case search
    }

    public struct Row: Equatable {
        public let kind: RowKind
        public let raw: String
        public let name: String?
        public let pinnedProfileKey: String?

        public init(kind: RowKind, raw: String, name: String? = nil,
                    pinnedProfileKey: String? = nil)
        {
            self.kind = kind
            self.raw = raw
            self.name = name
            self.pinnedProfileKey = pinnedProfileKey
        }

        var routingText: String {
            if let name {
                return "\(name) \(raw)"
            }
            return raw
        }
    }

    public enum Kind: Equatable {
        case link
        case route
    }

    public struct Draft: Equatable {
        public let kind: Kind
        public let row: Row
        public var text: String
        public var pristine = true
        public var profileKey: String?
        public var error: String?
    }

    public enum State: Equatable {
        case closed
        case options(Row)
        case compose(Draft)
        case profiles(Draft, ProfilePicker)
        case openIn(Row, ProfilePicker)
    }

    public enum OpenIn: Equatable {
        case profile(BrowserProfile)
        case lastUsed(Browser)
        case app(bundleID: String, name: String)
    }

    public enum Key: Equatable {
        case character(Character)
        case tab
        case enter
        case delete
        case escape
    }

    public enum Effect: Equatable {
        case nothing
        case dismissed
        case addLink(name: String, url: String, profileKey: String?)
        case removeLink(name: String)
        case addRoute(pattern: String, profileKey: String)
        case removeRoute(pattern: String)
        case openOnce(OpenIn)
    }

    public struct Item: Equatable {
        public enum Role: Equatable {
            case openIn
            case addLink
            case route
            case removeLink
            case removeRoute
            case profile(pinned: Bool)
            case choice(selected: Bool)

            public var isDestructive: Bool {
                switch self {
                case .removeLink, .removeRoute: true
                default: false
                }
            }
        }

        public let key: String
        public let title: String
        public let role: Role
        public let detail: String?
    }

    public struct Options: Equatable {
        public let items: [Item]
        public let error: String?
        public let note: String?
    }

    public struct Compose: Equatable {
        public let header: String
        public let text: String
        public let placeholder: String
        public let verdict: String
        public let problem: Bool
        public let control: Item?
        public let detail: String?
        public let footer: String
    }

    public struct Profiles: Equatable {
        public let header: String
        public let items: [Item]
        public let footer: String
    }

    public struct Rendering: Equatable {
        public var options: Options?
        public var compose: Compose?
        public var profiles: Profiles?
    }

    public private(set) var state: State = .closed

    private var optionsFailure: String?

    public init() {}

    public var isOpen: Bool {
        state != .closed
    }

    public mutating func toggle(on row: Row?, in context: WebContext) {
        guard case .closed = state else {
            state = .closed
            return
        }
        guard let row, !options(for: row, in: context).items.isEmpty else { return }
        optionsFailure = nil
        state = .options(row)
    }

    public mutating func close() {
        optionsFailure = nil
        state = .closed
    }

    public mutating func failed(_ message: String) {
        switch state {
        case var .compose(draft), var .profiles(draft, _):
            draft.error = message
            state = .compose(draft)
        case .options, .openIn:
            optionsFailure = message
        case .closed:
            break
        }
    }

    public mutating func handle(_ key: Key, in context: WebContext) -> Effect {
        switch state {
        case .closed:
            return .nothing
        case let .options(row):
            return handleOptions(key, row: row, in: context)
        case let .compose(draft):
            return handleCompose(key, draft: draft, in: context)
        case let .profiles(draft, picker):
            return handleProfiles(key, draft: draft, picker: picker)
        case let .openIn(row, picker):
            var picker = picker
            switch picker.handle(Self.pickerKey(key)) {
            case .stay:
                state = .openIn(row, picker)
                return .nothing
            case .cancelled:
                state = .options(row)
                return .nothing
            case let .chose(.profile(key)):
                guard let profile = context.profiles[key] else { return .nothing }
                state = .closed
                return .openOnce(.profile(profile))
            case let .chose(.lastUsed(browser)):
                state = .closed
                return .openOnce(.lastUsed(browser))
            case let .chose(.app(bundleID)):
                state = .closed
                return .openOnce(.app(bundleID: bundleID, name: context.appName(bundleID)))
            case .chose(.inherit):
                return .nothing
            }
        }
    }

    private static func pickerKey(_ key: Key) -> ProfilePicker.Key {
        switch key {
        case let .character(character): .character(character)
        case .tab: .tab
        case .enter: .enter
        case .delete: .delete
        case .escape: .escape
        }
    }

    private func picker(for draft: Draft, in context: WebContext) -> ProfilePicker {
        let current: ProfilePicker.Choice? = draft.profileKey.map { .profile($0) }
            ?? (draft.kind == .link ? .inherit : nil)
        let inherited = context.resolve(pinned: nil, routedOn: draft.row.raw)
        return ProfilePicker(profiles: context.profiles, unreadable: context.unreadable,
                             defaultBundleID: context.defaultBrowser.browser?.bundleID,
                             keys: context.browserKeys,
                             blank: draft.kind == .link ? .inherit : .none, current: current,
                             inheritDetail: "\(inherited.profile.display) · \(inherited.source.label)")
    }

    private mutating func handleOptions(_ key: Key, row: Row,
                                        in context: WebContext) -> Effect
    {
        switch key {
        case .escape:
            state = .closed
            return .dismissed
        case .enter:
            guard let first = options(for: row, in: context).items.first else { return .nothing }
            return fire(first.role, row: row, in: context)
        case let .character(character):
            let typed = String(character).lowercased()
            guard let item = options(for: row, in: context).items
                .first(where: { $0.key == typed }) else { return .nothing }
            return fire(item.role, row: row, in: context)
        case .tab, .delete:
            return .nothing
        }
    }

    private mutating func fire(_ role: Item.Role, row: Row, in context: WebContext) -> Effect {
        switch role {
        case .openIn:
            let current: ProfilePicker.Choice? = switch context.destination(pinned: row.pinnedProfileKey, routedOn: row.routingText) {
            case let .profile(resolved):
                context.profileKeys.first { context.profiles[$0] == resolved.profile }.map { .profile($0) }
            case let .app(bundleID, _):
                .app(bundleID)
            }
            let defaultID = context.defaultBrowser.bundleID
            let picker = ProfilePicker(profiles: context.profiles, apps: context.installed,
                                       unreadable: context.unreadable,
                                       defaultBundleID: defaultID.isEmpty ? nil : defaultID,
                                       keys: context.browserKeys, blank: .lastUsed, current: current)
            guard !picker.isEmpty else { return .nothing }
            optionsFailure = nil
            state = .openIn(row, picker)
            return .nothing
        case .addLink:
            begin(.link, on: row, in: context)
            return .nothing
        case .route:
            begin(.route, on: row, in: context)
            return .nothing
        case .removeLink:
            guard let name = row.name else { return .nothing }
            return .removeLink(name: name)
        case .removeRoute:
            guard let pattern = routePattern(for: row, in: context) else { return .nothing }
            return .removeRoute(pattern: pattern)
        case .profile, .choice:
            return .nothing
        }
    }

    private mutating func begin(_ kind: Kind, on row: Row, in context: WebContext) {
        let prefill: String = switch (kind, row.kind) {
        case (.link, _):
            WebJsonEditor.suggestedName(for: row.raw)
        case (.route, .search):
            WebJsonEditor.suggestedPattern(forSearch: row.raw)
        case (.route, _):
            WebJsonEditor.suggestedPattern(for: row.raw)
        }
        let seed: String? = kind == .route
            ? (resolvedKey(for: row, in: context) ?? context.profileKeys.first)
            : nil
        optionsFailure = nil
        state = .compose(Draft(kind: kind, row: row, text: prefill, profileKey: seed))
    }

    private mutating func handleCompose(_ key: Key, draft: Draft,
                                        in context: WebContext) -> Effect
    {
        var draft = draft
        switch key {
        case .escape:
            state = .options(draft.row)
            return .nothing
        case .tab:
            guard !context.profiles.isEmpty else { return .nothing }
            state = .profiles(draft, picker(for: draft, in: context))
            return .nothing
        case .delete:
            guard !draft.text.isEmpty else { return .nothing }
            draft.text = draft.pristine ? "" : String(draft.text.dropLast())
            draft.pristine = false
            draft.error = nil
            state = .compose(draft)
            return .nothing
        case let .character(character):
            let added = draft.kind == .link
                ? WebJsonEditor.normalizeName(String(character))
                : WebJsonEditor.normalizePattern(String(character))
            guard !added.isEmpty else { return .nothing }
            draft.text = (draft.pristine ? "" : draft.text) + added
            draft.pristine = false
            draft.error = nil
            state = .compose(draft)
            return .nothing
        case .enter:
            guard problem(for: draft, in: context) == nil else { return .nothing }
            switch draft.kind {
            case .link:
                return .addLink(name: WebJsonEditor.normalizeName(draft.text),
                                url: draft.row.raw, profileKey: draft.profileKey)
            case .route:
                return .addRoute(pattern: WebJsonEditor.normalizePattern(draft.text),
                                 profileKey: draft.profileKey ?? "")
            }
        }
    }

    private mutating func handleProfiles(_ key: Key, draft: Draft,
                                         picker: ProfilePicker) -> Effect
    {
        var draft = draft
        var picker = picker
        switch picker.handle(Self.pickerKey(key)) {
        case .stay:
            state = .profiles(draft, picker)
        case .cancelled:
            state = .compose(draft)
        case let .chose(.profile(key)):
            draft.profileKey = key
            draft.error = nil
            state = .compose(draft)
        case .chose(.inherit):
            draft.profileKey = nil
            draft.error = nil
            state = .compose(draft)
        case .chose(.lastUsed), .chose(.app):
            draft.error = nil
            state = .compose(draft)
        }
        return .nothing
    }

    public func options(for row: Row, in context: WebContext) -> Options {
        var items: [Item] = []
        if row.kind == .domain {
            items.append(Item(key: "a", title: "Add link", role: .addLink, detail: nil))
        }
        let verb = row.kind == .search ? "Route this search" : "Route this host"
        items.append(Item(key: "r", title: verb, role: .route, detail: nil))
        if !context.profiles.isEmpty {
            items.append(Item(key: "o", title: "Open in…", role: .openIn, detail: nil))
        }
        if row.kind == .link {
            items.append(Item(key: "d", title: "Remove link", role: .removeLink, detail: nil))
        }
        if let pattern = routePattern(for: row, in: context) {
            items.append(Item(key: "x", title: "Remove route", role: .removeRoute,
                              detail: pattern))
        }
        let note = row.kind == .search
            ? "routes match what you type, so there is nothing to name"
            : nil
        return Options(items: items, error: nil, note: note)
    }

    private func routePattern(for row: Row, in context: WebContext) -> String? {
        context.resolve(pinned: row.pinnedProfileKey, routedOn: row.routingText)
            .source.routePattern
    }

    private func resolvedKey(for row: Row, in context: WebContext) -> String? {
        let resolved = context.resolve(pinned: row.pinnedProfileKey, routedOn: row.routingText)
        return context.profileKeys.first { context.profiles[$0] == resolved.profile }
    }

    public func problem(for draft: Draft, in context: WebContext) -> String? {
        if let error = draft.error {
            return error
        }
        switch draft.kind {
        case .link:
            return WebJsonEditor.nameProblem(draft.text, url: draft.row.raw,
                                             existing: context.links)
        case .route:
            return WebJsonEditor.patternProblem(draft.text, profileKey: draft.profileKey,
                                                existing: context.routes)
        }
    }

    public func rendering(in context: WebContext) -> Rendering {
        switch state {
        case .closed:
            return Rendering()
        case let .options(row):
            var options = options(for: row, in: context)
            if let optionsFailure {
                options = Options(items: options.items, error: optionsFailure, note: options.note)
            }
            return Rendering(options: options)
        case let .compose(draft):
            return Rendering(compose: compose(draft, in: context))
        case let .profiles(draft, picker):
            return Rendering(compose: compose(draft, in: context),
                             profiles: Self.profiles(picker.rendering(header: "Opens in")))
        case let .openIn(row, picker):
            var options = options(for: row, in: context)
            if let optionsFailure {
                options = Options(items: options.items, error: optionsFailure, note: options.note)
            }
            return Rendering(options: options,
                             profiles: Self.profiles(picker.rendering(header: "Open in, once")))
        }
    }

    private func compose(_ draft: Draft, in context: WebContext) -> Compose {
        let problem = problem(for: draft, in: context)
        switch draft.kind {
        case .link:
            let name = WebJsonEditor.normalizeName(draft.text)
            let resolved = context.resolve(pinned: draft.profileKey, routedOn: draft.row.raw)
            return Compose(
                header: "Add a link",
                text: name,
                placeholder: "type a name",
                verdict: problem ?? "[lode][⏎] \(name) opens \(WebRouting.normalize(draft.row.raw))",
                problem: problem != nil,
                control: profileControl(draft, in: context),
                detail: "opens in \(resolved.profile.display) · \(resolved.source.phrase)",
                footer: "⌫ back up    esc back",
            )
        case .route:
            let pattern = WebJsonEditor.normalizePattern(draft.text)
            let target = draft.profileKey.flatMap { context.profiles[$0] }
            return Compose(
                header: "Route by pattern",
                text: pattern,
                placeholder: "type a pattern",
                verdict: problem
                    ?? "anything matching \(pattern) opens in \(target?.display ?? draft.profileKey ?? "")",
                problem: problem != nil,
                control: profileControl(draft, in: context),
                detail: target.map { "opens in \($0.display) · \($0.browser.label)" },
                footer: "⌫ back up    esc back",
            )
        }
    }

    private func profileControl(_ draft: Draft, in context: WebContext) -> Item? {
        guard !context.profiles.isEmpty else { return nil }
        let pinned = draft.profileKey.flatMap { context.profiles[$0] }
        return Item(key: "⇥", title: "Profile",
                    role: .profile(pinned: draft.profileKey != nil),
                    detail: pinned?.display ?? draft.profileKey ?? "Inherit")
    }

    private static func profiles(_ rendering: ProfilePicker.Rendering) -> Profiles {
        Profiles(header: rendering.header,
                 items: rendering.items.map {
                     Item(key: $0.key, title: $0.title, role: .choice(selected: $0.selected), detail: $0.detail)
                 },
                 footer: rendering.footer)
    }
}
