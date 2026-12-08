import Stoic

enum EarResidency: Lifecycle {
    static let name = "lodestar.ears"

    enum Principal: Hashable, Sendable, Codable { case lodestar }

    enum Load: Hashable, Sendable, Codable {
        case draft
        case phrase
    }

    struct State: Hashable, Sendable, Codable {
        var draft = false
        var phrases = 0
        var loading: Load?
        var pressed = false
        var modelPressed = false

        var busy: Bool {
            draft || loading != nil || phrases > 0
        }
    }

    enum Event: Hashable, Sendable, Codable {
        case opened
        case closed
        case arrived
        case phraseBegan(cold: Bool)
        case phraseEnded
        case loadEnded(loaded: Bool)
        case warning
        case critical
    }

    enum Effect: Hashable, Sendable, Codable {
        case load(Load)
        case loadModel
        case prepareLive
        case keepEars, restEars
        case keepModel, restModel
        case unloadEars
        case unloadBehind
        case unloadLive
        case releaseModel
    }

    static func transition(from state: State, on event: Event) -> Step {
        var next = state
        var effects: [Effect] = []

        func held() -> Bool {
            next.loading != nil || next.phrases > 0
        }
        func letModelGo() {
            effects.append(.releaseModel)
            next.modelPressed = held()
            if !next.modelPressed {
                effects.append(.unloadBehind)
            }
        }
        func letGo() {
            next.pressed = held()
            if !next.pressed {
                effects += [.keepEars, .unloadEars, .unloadLive]
            }
        }

        switch event {
        case .opened:
            next.draft = true
            effects += [.keepEars, .keepModel, .prepareLive]
            if state.loading == nil {
                next.loading = .draft
                effects.append(.load(.draft))
            }
        case .closed:
            next.draft = false
            effects.append(.restModel)
            if state.modelPressed {
                letModelGo()
            }
            if state.pressed {
                letGo()
            } else {
                effects.append(.restEars)
            }
        case .arrived:
            if state.loading == nil {
                next.loading = .draft
                effects.append(.load(.draft))
            }
            if !state.draft, state.phrases == 0 {
                effects.append(.restEars)
            }
        case let .phraseBegan(cold):
            next.phrases += 1
            effects.append(.keepEars)
            if cold, state.loading == nil {
                next.loading = .phrase
                effects.append(.load(.phrase))
            }
        case .phraseEnded:
            guard state.phrases > 0 else { return .invalid("a phrase ended that never began") }
            next.phrases -= 1
            guard !state.draft, next.phrases == 0 else { break }
            if state.modelPressed {
                letModelGo()
            }
            if state.pressed {
                letGo()
            } else {
                effects.append(.restEars)
            }
        case .loadEnded:
            guard let load = state.loading else { return .invalid("a load ended that never began") }
            next.loading = nil
            switch load {
            case .draft:
                if state.draft {
                    effects.append(.loadModel)
                }
            case .phrase:
                if state.draft {
                    next.loading = .draft
                    effects.append(.load(.draft))
                }
            }
            if !state.draft, state.phrases == 0 {
                if state.modelPressed {
                    letModelGo()
                }
                if state.pressed {
                    letGo()
                }
            }
        case .warning:
            if state.draft {
                next.modelPressed = true
            } else {
                letModelGo()
            }
        case .critical:
            if state.draft {
                next.pressed = true
                next.modelPressed = true
            } else {
                letGo()
                letModelGo()
            }
        }
        return next == state ? .stay(effects: effects) : .to(next, effects: effects)
    }
}

enum IdleSpan: Lifecycle {
    static let name = "lodestar.idle-span"

    enum Principal: Hashable, Sendable, Codable { case lodestar }

    enum State: Hashable, Sendable, Codable {
        case kept
        case counting(Duration)
        case over
    }

    enum Event: Hashable, Sendable, Codable {
        case keep
        case count(Duration)
        case elapsed
    }

    enum Effect: Hashable, Sendable, Codable { case letGo }

    static func transition(from state: State, on event: Event) -> Step {
        switch (state, event) {
        case (.kept, .keep): .ignore
        case (_, .keep): .to(.kept)
        case let (_, .count(span)): .to(.counting(span))
        case (.counting, .elapsed): .to(.over, effects: [.letGo])
        case (.kept, .elapsed), (.over, .elapsed): .ignore
        }
    }

    static func timeout(in state: State) -> Timeout? {
        guard case let .counting(span) = state else { return nil }
        return .after(span, send: .elapsed)
    }
}
