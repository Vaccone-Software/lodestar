import Stoic

/// Lode as the hand holds it, and the chord phrase that lives inside one
/// hold: the one account of "lode is down" the engine keeps.
///
/// The phrase is the chord: letters summoned under one unbroken hold of
/// lode compose, the first taking the stage as any summon does and every
/// one after it joining beside (`lode G B` is Ghostty beside Brave).
/// Lifting lode ends it. A summon carries its phrase as an id
/// (`Phrase`), so a later letter's window, placed whenever it arrives,
/// joins exactly its own phrase's undo step and no other.
///
/// Reconciled from every event's flags (`held`): a keyDown or a flags
/// change that shows lode up ends the phrase whatever came before, so a
/// release that never arrived heals on the next event. An outage that may
/// have swallowed the release (`lost`) ends it too, even with lode down
/// again by the next event, because the hold cannot be known to have been
/// unbroken. What lode is after an outage is `unsure` until an event says;
/// see `isFreshHold` for what that changes.
///
/// Pure and synchronous, on purpose: the tap reads it inside its callback.
public enum LodePhase: Hashable, Sendable {
    /// Lode is up.
    case up
    /// Lode is down, and nothing has been summoned under this hold.
    case down
    /// Lode is down, and the phrase with this id has summoned under it.
    case phrase(Int)
    /// The tap was off: lode may be up or still down. No phrase stands.
    case unsure

    public enum Event: Hashable, Sendable {
        /// An event's flags say whether lode is down: a flags change, or a
        /// key (a tapped lode's armed key counts as down for that key).
        case held(Bool)
        /// A graph letter summoned. `fresh` is the id a phrase it opens
        /// takes.
        case summon(fresh: Int)
        /// The grammar dropped what was in flight. The hand is as it was,
        /// and the phrase is over.
        case grammarReset
        /// The tap went off: what lode did meanwhile is not known.
        case lost
    }

    /// What a summon is, in its phrase: the letter that opens it, or a
    /// letter joining it.
    public enum Phrase: Hashable, Sendable {
        case opens(Int)
        case joins(Int)

        public var id: Int {
            switch self {
            case .opens(let id), .joins(let id): return id
            }
        }

        /// A later letter of its phrase: it goes beside, and rides the
        /// phrase's undo step.
        public var joins: Bool {
            if case .joins = self { return true }
            return false
        }
    }

    /// Whether lode reading down on a flags change is the thumb starting a
    /// hold, the edge the chain clock and a tapped lode's arm answer to.
    /// From `up`, any reading of lode down is. From `unsure`, any but a
    /// change of shift (`shiftChanged`): a thumb kept on lode through an
    /// outage, read again when shift comes down, is the same hold going on,
    /// while lode pressed again is a new one, under whatever key code it
    /// arrives with (a remapper's or a hyper-key shim's included).
    public static func isFreshHold(from state: LodePhase, held: Bool, shiftChanged: Bool) -> Bool {
        guard held else { return false }
        switch state {
        case .up: return true
        case .unsure: return !shiftChanged
        case .down, .phrase: return false
        }
    }

    public static func transition(from state: LodePhase, on event: Event) -> Transition<LodePhase, Event> {
        switch (state, event) {
        case (.up, .held(true)):
            return .to(.down)
        case (.down, .held(true)), (.phrase, .held(true)):
            return .stay
        case (.up, .held(false)):
            return .stay
        case (.unsure, .held(let held)):
            return .to(held ? .down : .up)
        case (.down, .held(false)), (.phrase, .held(false)):
            return .to(.up)
        case (.down, .summon(let fresh)):
            return .to(.phrase(fresh))
        // A later letter of the phrase standing, or a letter with lode up
        // (a sticky chain finished after the lift): no phrase to start.
        case (.phrase, .summon), (.up, .summon), (.unsure, .summon):
            return .stay
        case (.phrase, .grammarReset):
            return .to(.down)
        case (.down, .grammarReset), (.up, .grammarReset), (.unsure, .grammarReset):
            return .stay
        case (.down, .lost), (.phrase, .lost), (.up, .lost):
            return .to(.unsure)
        case (.unsure, .lost):
            return .stay
        }
    }

    /// The summon a graph letter makes from `state`: joining the phrase
    /// standing, or opening one of its own as `fresh`.
    public static func phrase(summoningIn state: LodePhase, fresh: Int) -> Phrase {
        if case .phrase(let id) = state { return .joins(id) }
        return .opens(fresh)
    }

    /// Where `event` leaves the phase.
    public func after(_ event: Event) -> LodePhase {
        if case .to(let next, _) = Self.transition(from: self, on: event) { return next }
        return self
    }
}
