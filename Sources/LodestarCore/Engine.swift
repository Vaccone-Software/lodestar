import CoreGraphics

/// The chain grammar, extracted pure. The core decides — the AppKit shell
/// executes. Every keypress maps to (state transition, [effect]) given
/// oracle answers about the world; nothing here touches AX, panels, or
/// timers, which is what makes the grammar testable.

public enum ChainKind: String, Equatable {
    case graph, breath
}

/// The outcome of a breath operation against the stores — the seam
/// between grammar (core) and world (actions).
public enum ChainStep: Equatable {
    case done(flash: String?)
    case continuing(hint: String?)
    case failed(flash: String)
}

public enum GraphResolution: Equatable {
    case leaf, deeper, miss
}

/// What a label does to the card it names. The label always names the card;
/// the modifier names the verb.
public enum PasteAction: Equatable {
    /// Paste as plain text — the common case, and what a bare label does.
    case plain
    /// Paste as copied: rich text, HTML, or whatever proprietary flavour the
    /// source app offered. An image has no plain form, so both are the image.
    case native
    /// Paste Lodestar's reading of the card: a colour's name, the time
    /// in your zone, a measurement converted, a column's sum. `⌃` says
    /// it, everywhere, and a card with no reading answers nothing.
    case reading
    /// Open the card's actions: keep, edit, delete, exclude.
    case panel
}

/// What the shell must do in response to a keypress, in order.
public enum EngineEffect: Equatable {
    /// Hand the event back to the system untouched.
    case passThrough
    case exitHints
    case hintBackspace
    case hintRescan
    case exitSelect
    case selectBackspace
    /// ⌘V while select or hints is up: the pasteboard's text joins the
    /// search, the way it would join any other input.
    case selectPaste
    case dismissCheat
    case toggleCheat
    case hideBars
    case showSearcher
    case showWebBar
    case showCommandsBar
    /// Open the draft through one of its doors. Speak listens in insert
    /// mode; edit opens silent in normal mode with the field pulled in.
    case showDraft(door: Draft.Door)
    /// The draft is already up: the same keys set its posture instead —
    /// idempotent, so `.` always means "I am about to speak" whatever
    /// was true a moment ago. A toggle would need reading first.
    case draftPosture(door: Draft.Door)
    case openWindowChooser
    case maximizeFocused(beside: Bool)
    case enterScroll
    case scrollGuide
    /// Scroll mode ended. The reason is the record's: how the lens is
    /// left says what it is used for.
    case scrollExit(reason: ScrollExit = .verb)
    /// `fast` is shift: the same key, three times the distance.
    case scrollDirectionDown(String, fast: Bool)
    case scrollDirectionUp(String)
    case scrollHalfPage(down: Bool)
    case scrollFullPage(down: Bool)
    case scrollTapG
    case scrollToBottom
    /// `0` and `$`: the horizontal ends, vim's own names for them.
    case scrollToSide(left: Bool)
    case scrollCancelPendingG
    /// The aim band inside scroll mode closed — a pick landed the
    /// pointer, or escape stepped back. Select's machine stands down;
    /// scroll mode itself is still on.
    case scrollAimEnd
    case openSettings
    case flipOrientation
    case undoLayout
    case redoLayout
    case indexJump(Int)
    case reorder(Int)
    case moveDisplay(direction: Int, beside: Bool)
    /// `phrase`: the chord phrase the summon belongs to (`LodePhase`). A
    /// letter that joins one (a second or later letter under one lode
    /// hold) is counted by the shell, and its placement rides the undo
    /// step of its own phrase's first letter, whenever its window lands.
    case summonGraph(letters: [String], beside: Bool, phrase: LodePhase.Phrase)
    case flash(String)
    case showGuide(kind: ChainKind, letters: [String], deleting: Bool, note: String?)
    case hideGuide
    case enterPaste
    case exitPaste
    case pasteRecent(label: String, action: PasteAction)
    case pastePinned(slot: Int, action: PasteAction)
    case pasteSearchBegin
    case pasteSearchEnd
    case pasteSearchType(String)
    /// ⌘V in the strip's search: the pasteboard's text joins the query.
    case pasteSearchPaste
    case pasteSearchDelete(SearchDeletion)
    case pasteSearchMove(delta: Int)
    case pasteSearchCommit(action: PasteAction)
    case pastePanelShow
    case pastePanelDismiss
    case pastePanelAct(PanelAction)
    /// `E` on an image card: the image opens large above the strip, the
    /// card lit beneath it, the way a text card opens in the draft.
    case pasteImageShow
    /// The image door closes: `esc` or `⏎` inside it, `S` on its way to
    /// the save band, or anything from outside — a lode verb, a ⌘
    /// chord, a click elsewhere, the strip's toggle. The reason is for
    /// the record.
    case pasteImageClose(reason: String)
    /// The door's own keys: `h` `j` `k` `l` pan the picture, shifted a
    /// stride further as in scroll mode; `+` and `-` zoom about the
    /// center of what is shown.
    case pasteImageMove(key: String, fast: Bool)
    case pasteImageZoom(in: Bool)
    /// `S` on an image card, or inside its door: the strip's band becomes
    /// a name for the file. Typed like the search, never key.
    case pasteSaveBegin
    case pasteSaveType(String)
    case pasteSaveDelete(SearchDeletion)
    /// ⌘V in the save band: the pasteboard's text joins the name — a path
    /// copied from somewhere is the common case.
    case pasteSavePaste
    /// `⏎` in the save band: the image is written under the name typed,
    /// or the offered one when nothing was.
    case pasteSaveCommit
    /// `esc` in the save band: back to the strip, nothing written.
    case pasteSaveEnd
    /// `⇥` in Keep: the list of apps the clips came from opens under the
    /// bar, alphabetical, with a field of its own. Typing narrows it,
    /// `⏎` filters the clips to the chosen app, `esc` closes the list.
    case pasteSourceShow
    case pasteSourceType(String)
    case pasteSourceDelete(SearchDeletion)
    case pasteSourceMove(delta: Int)
    case pasteSourcePick
    case pasteSourceClose
    /// Bring: the words typed so far search the other windows. `⏎` brings
    /// the best match, `⌥` and a card's letter any other, `⇧` with either
    /// the whole line instead of the token; `⇥` lists the apps.
    case bringType(String)
    case bringDelete(SearchDeletion)
    case bringPaste
    case bringPick(label: String, line: Bool)
    case bringCommit(line: Bool)
    case bringSourceShow
    case bringSourceType(String)
    case bringSourceDelete(SearchDeletion)
    case bringSourceMove(delta: Int)
    case bringSourcePick
    case bringSourceClose
    case exitBring
    /// A keepsake's name, written in its own place. `fresh` is a clip
    /// just kept, whose name is offered from its first words and whose
    /// `esc` lets it go again; otherwise a keepsake being renamed, whose
    /// `esc` keeps the name it had. `⌘1`–`⌘4` moves it to that place.
    case pasteNameBegin(fresh: Bool)
    case pasteNameType(String)
    case pasteNameDelete(SearchDeletion)
    case pasteNamePaste
    case pasteNameMove(slot: Int)
    case pasteNameCommit
    case pasteNameCancel
    /// The clip door closes from outside its own two keys — a lode verb,
    /// a ⌘ chord, a click elsewhere, the strip's toggle. The shell ends
    /// it the way escape would: changed text is kept as a new card. The
    /// reason is for the record.
    case pasteDoorClose(reason: String)
}

public extension EngineEffect {
    /// Does running this effect take the shared glass panel away from
    /// whatever was on it?
    ///
    /// The coach's chip is the only thing that lives on that panel long
    /// enough to be stolen from, and being stolen from is correct — a
    /// chain guide is pending state the hand is waiting on, an offer is a
    /// suggestion that can wait. What matters is that the theft is
    /// *recorded*, because an offer is spent by being read, not by being
    /// drawn.
    ///
    /// `hideGuide` is the one that has to be here and is easiest to
    /// forget: it draws nothing, so it does not look like a claim, but
    /// `hud.hide()` orders the panel out and every completed chain emits
    /// one (`graphStep`, `.leaf`). Left off this list it erased the chip
    /// while the controller went on believing it stood, and the offer was
    /// billed ten seconds later to a user who had seen it for a third of
    /// a second.
    var claimsSurface: Bool {
        switch self {
        case .showSearcher, .showWebBar, .showCommandsBar, .showDraft, .openWindowChooser,
             .enterPaste, .toggleCheat, .showGuide, .scrollGuide, .hideBars,
             .hideGuide:
            return true
        default:
            return false
        }
    }
}

/// How scroll mode was left. `escape` and `lode` (lode J, lode esc) are
/// the quiet ways out; `verb` is exit-and-execute; `toggle` the backtick
/// again; `click` and `wheel` are the hand reaching for the pointer, which
/// ends the lens on its own; `reset` is the tap restarting.
public enum ScrollExit: String, Equatable {
    case escape, lode, verb, toggle, click, wheel, reset
}

/// How much of the query a backspace takes.
public enum SearchDeletion: Equatable {
    case character, word, all
}

/// The rare half of a card's life, kept off the hot path deliberately.
public enum PanelAction: Equatable {
    case pin, delete, excludeApp
    /// A copy of files: show them in the Finder, open them, or move them
    /// into the folder the Finder shows. Each ends the strip, because what
    /// comes next happens in another app.
    case reveal, open, moveHere
    /// Open the card's text in the draft, silent: read it large, edit it,
    /// `⏎` saves it to the card and `esc` steps back to the strip.
    case edit
}

/// The world as the grammar sees it: queries about what is visible, and
/// store operations that report how they went. The shell owns the real
/// implementations; tests script them.
public protocol EngineWorld: AnyObject {
    func resolveGraph(_ letters: [String]) -> GraphResolution
    /// Was this address replaced by one the user accepted? The new
    /// address, shown, when so. Asked only on a miss, so it costs nothing
    /// on the path that resolves.
    func supersededBy(_ letters: [String]) -> String?
    func breathGo(_ letters: [String]) -> ChainStep
    func breathBind(_ letters: [String]) -> ChainStep
    func breathDelete(_ letters: [String]) -> ChainStep
    func breathUpdateLatest() -> ChainStep
    /// Enter scroll mode; false when there is nothing to scroll.
    func enterScroll() -> Bool
    /// `/` inside scroll mode: select's machine opens at the aim door,
    /// where a pick moves the pointer and nothing else. False when there
    /// is no window to read.
    func enterScrollAim() -> Bool
    /// Enter hints on the focused window; false when there is none.
    func enterHints(sticky: Bool) -> Bool
    /// The editor is on: `lode ⇥` is its lens.
    var editorActive: Bool { get }
    /// `lode ⇥` with the editor on: a letter on every mark. False when
    /// there are none.
    func enterEditor() -> Bool
    /// Open the clipboard strip; false when nothing has been copied yet.
    func enterPaste() -> Bool
    /// Why the strip has nothing to show when the history is not simply empty
    /// (it is still opening, or its key is unavailable); nil otherwise.
    var historyNotice: String? { get }
    /// Does a card answer to this address at this moment? Letters address
    /// the recents on show, digits the filled pin slots. Asked before ⌘ is
    /// treated as addressing the strip rather than the app underneath.
    func pasteCardExists(address: String) -> Bool
    /// Is the card whose actions stand an image? `E` opens an image large
    /// where it opens a text card in the draft; the grammar asks rather
    /// than guessing, because the two doors are different machines.
    func pastePanelIsImage() -> Bool
    /// Is the card whose actions stand a keepsake? `K` keeps a clip and
    /// lets a keepsake go; `R` renames only a keepsake.
    func pastePanelIsKept() -> Bool
    /// Is the card whose actions stand a copy of files? `F` shows them in
    /// the Finder only then.
    func pastePanelIsFiles() -> Bool
    /// Is it one file? `O` opens it. A group does not open: a dozen windows
    /// at once is never what a key was pressed for.
    func pastePanelOpens() -> Bool
    /// Is the door that stands open on a file, not on a picture the strip
    /// kept? A file is not the clipboard's to save, so `S` means nothing in
    /// it.
    func pasteDoorIsFile() -> Bool
    /// Could the card's files be moved here? A copy of files with the
    /// Finder in front: `M` moves them into the folder it shows.
    func pastePanelMovesHere() -> Bool
    /// A plain letter while hints are up — the overlay narrows or fires.
    /// Shift fires a pick; control, held with it, right-clicks instead —
    /// the system's own word for a secondary click. Which button is a
    /// variant of the fire, carried by the keystroke that completes it:
    /// on a two-letter label, the last key decides.
    func hintType(_ letter: String, shift: Bool, control: Bool) -> HintStep
    /// The same key with ⌥ read too. Only the editor's lens answers to it
    /// (⌥ and a letter learns the word); everywhere else it is the key.
    func hintType(_ letter: String, shift: Bool, control: Bool, option: Bool) -> HintStep
    /// Enter select on the focused window; false when there is none.
    func enterSelect() -> Bool
    /// Open Bring over the app in front: its other windows, and every
    /// other app's, are read for text. `carryingQuery` is Keep's search
    /// handing its words over. False when there is nothing in front to
    /// bring into.
    func enterBring(carryingQuery: Bool) -> Bool
    /// Is Keep's search still empty? `=` hands an empty search to Bring;
    /// with words typed it is a character like any other.
    func pasteQueryIsEmpty() -> Bool
    /// Does a Bring card stand on this label right now? A pick with
    /// nothing behind it is swallowed, never a reason to close.
    func bringCardExists(_ label: String) -> Bool
    /// Does the card at this address have a reading to paste? `nil` is the
    /// search's best match. `⌃` on a card without one does nothing.
    func pasteReadingExists(address: String?) -> Bool
    /// Does the search have a best match to take? `⏎` on a query nothing
    /// answers has nothing to commit, and ending the search over it would
    /// throw the query away.
    func pasteBestMatchExists() -> Bool
    /// A key while select is up — search, label, anchor, or finish.
    func selectKey(_ key: String, shift: Bool) -> SelectStep
    /// ⌘C while select is up: take what is anchored so far. `.done` when
    /// something was copied and the mode is over, `.pending` when there
    /// was nothing anchored yet to take.
    func selectCopy() -> SelectStep
    /// Would Escape right now take the anchored word? Only when a start
    /// anchor stands with no far end yet.
    var selectEscapeCopies: Bool { get }
    /// Escape's copy: the same ending ⌘C reaches, quietly. The mode ends
    /// either way, so there is nothing to answer.
    func selectEscapeCopy()
    var searcherVisible: Bool { get }
    var webBarVisible: Bool { get }
    var commandsBarVisible: Bool { get }
    /// The draft is up, so its door keys set posture rather than reopen.
    var draftVisible: Bool { get }
    var cheatVisible: Bool { get }
    var hasFocusedApp: Bool { get }
}

public extension EngineWorld {
    /// Worlds without an editor keep `lode ⇥` for the tabs.
    var editorActive: Bool { false }
    func enterEditor() -> Bool { false }
    func pastePanelIsKept() -> Bool { false }
    func pastePanelIsFiles() -> Bool { false }
    func pastePanelOpens() -> Bool { false }
    func pasteDoorIsFile() -> Bool { false }
    func pastePanelMovesHere() -> Bool { false }
    func hintType(_ letter: String, shift: Bool, control: Bool, option: Bool) -> HintStep {
        hintType(letter, shift: shift, control: control)
    }
    func enterBring(carryingQuery: Bool) -> Bool { false }
    func bringCardExists(_ label: String) -> Bool { true }
    func pasteQueryIsEmpty() -> Bool { true }
    func pasteReadingExists(address: String?) -> Bool { true }
    func pasteBestMatchExists() -> Bool { true }
    var historyNotice: String? { nil }
}

public struct EngineCore {
    public enum State: Equatable {
        case idle
        case chain(kind: ChainKind, letters: [String], deleting: Bool)
        case scroll
        /// Scroll mode's `/`: the aim band is up and every key is
        /// select's, typed against what the screen shows. A pick warps the
        /// pointer to the word and the mode steps back to `.scroll`, so
        /// the wheel that follows lands on whatever scrolls under it.
        case scrollAim
        case hints(sticky: Bool)
        case select
        case paste(searching: Bool)
        /// A card's actions are open; the shell remembers which card. The
        /// flag carries where to return — closing a panel opened mid-search
        /// must not silently drop you out of the search.
        case pastePanel(searching: Bool)
        /// A card is open in the draft above the strip. Every unheld key
        /// is the draft's, fed by the shell before the grammar sees it;
        /// the grammar keeps only the held keys and the way back.
        case pasteDoor(searching: Bool)
        /// An image card is open large above the strip. The grammar owns
        /// every key here: `esc` and `⏎` step back, `S` goes on to the
        /// save band, and everything else is the strip's own bargain.
        case pasteImage(searching: Bool)
        /// The band is a file name for an image. Typed the way the search
        /// is; `⏎` writes, `esc` steps back.
        case pasteSave(searching: Bool)
        /// The list of source apps is open under the bar. Typed the way
        /// the search is; `⏎` chooses, `esc` closes the list.
        case pasteSource(searching: Bool)
        /// A keepsake's name is being written in its place.
        case pasteName(searching: Bool)
        /// Bring is up; `listing` while its list of apps is open.
        case bring(listing: Bool)
    }

    /// The clip door closed on its own two keys — `⏎` saved, `esc`
    /// stepped back — and the strip is what the hand is looking at again,
    /// with the search band as it was. A no-op from any other state.
    public mutating func doorClosed() {
        switch state {
        case .pasteDoor(let searching), .pasteImage(let searching):
            state = .paste(searching: searching)
        default:
            break
        }
    }

    /// The shell found no card behind the label ⌘ named. Without this the
    /// panel state would stick with nothing drawn in it — a dead end whose
    /// only exit is escape.
    public mutating func dismissPastePanel() {
        if case .pastePanel(let searching) = state { state = .paste(searching: searching) }
    }

    /// ⇧⌘V, from the shell — the one trigger that lives outside the lode
    /// namespace, because pasting happens inside a stream of typing rather
    /// than between them.
    public mutating func openPaste(world: EngineWorld) -> [EngineEffect] {
        switch state {
        case .paste, .pastePanel:
            // The toggle closes the strip from either level — a card's
            // panel is still the strip, and re-entering from under it
            // would silently reset the search the panel rode in on.
            state = .idle
            return [.exitPaste]
        case .pasteDoor:
            state = .idle
            return [.pasteDoorClose(reason: "toggle"), .exitPaste]
        case .pasteImage:
            state = .idle
            return [.pasteImageClose(reason: "toggle"), .exitPaste]
        case .pasteSave:
            state = .idle
            return [.pasteSaveEnd, .exitPaste]
        case .pasteSource:
            state = .idle
            return [.pasteSourceClose, .exitPaste]
        case .pasteName:
            // The name as it stands is kept: closing Keep is not a
            // change of mind about keeping.
            state = .idle
            return [.pasteNameCommit, .exitPaste]
        default:
            break
        }
        // Bring lives inside Keep, so ⇧⌘V closes it the way it closes Keep.
        if case .bring = state {
            state = .idle
            return [.exitBring]
        }
        guard world.enterPaste() else { return [.flash(world.historyNotice ?? "⌂ nothing copied yet")] }
        // A lens or a chain in flight ends the way any other gesture ends
        // it, before Keep begins: left standing, its pill, overlay,
        // monitors or guide would outlive the engine's idea of it.
        let ending = endingEffects(scroll: .verb)
        state = .paste(searching: false)
        return ending + [.hideBars, .enterPaste]
    }

    /// What ends the chain or lens in flight, for a gesture about to take
    /// its place. Nothing for any other state.
    private func endingEffects(scroll reason: ScrollExit) -> [EngineEffect] {
        switch state {
        case .chain: return [.hideGuide]
        case .scroll: return [.scrollExit(reason: reason), .hideGuide]
        case .scrollAim: return [.scrollAimEnd, .scrollExit(reason: reason), .hideGuide]
        case .hints: return [.exitHints]
        case .select: return [.exitSelect]
        default: return []
        }
    }

    /// The hand reached for the pointer while the scroll lens was up — a
    /// click, or a wheel burst of its own — so the lens is over: the
    /// mode would otherwise stay on and swallow the typing that follows
    /// the click. The aim band goes with it. A no-op from any other state.
    public mutating func leaveScroll(reason: ScrollExit) -> [EngineEffect] {
        switch state {
        case .scroll:
            state = .idle
            return [.scrollExit(reason: reason), .hideGuide]
        case .scrollAim:
            state = .idle
            return [.scrollAimEnd, .scrollExit(reason: reason), .hideGuide]
        default:
            return []
        }
    }

    /// Something outside the keyboard ended the mode — a click landed
    /// elsewhere, so the strip is no longer what the user is looking at.
    /// Nothing to interpret, nothing to pass on.
    public mutating func leavePaste() -> [EngineEffect] {
        switch state {
        case .paste, .pastePanel:
            state = .idle
            return [.pastePanelDismiss, .exitPaste]
        case .pasteDoor, .pasteImage:
            return leaveDoor(reason: "click")
        case .pasteSave:
            state = .idle
            return [.pasteSaveEnd, .exitPaste]
        case .pasteSource:
            state = .idle
            return [.pasteSourceClose, .exitPaste]
        case .pasteName:
            state = .idle
            return [.pasteNameCommit, .exitPaste]
        case .bring:
            state = .idle
            return [.exitBring]
        default:
            return []
        }
    }

    /// The clip door ended from outside its own two keys — a click
    /// elsewhere, or a ⌘ chord the draft did not take, which is the
    /// strip's own rule: reaching for the app's shortcut says the strip
    /// is no longer what you are working in. The door closes with the
    /// edit kept, and the strip goes with it.
    public mutating func leaveDoor(reason: String) -> [EngineEffect] {
        switch state {
        case .pasteDoor:
            state = .idle
            return [.pasteDoorClose(reason: reason), .pastePanelDismiss, .exitPaste]
        case .pasteImage:
            state = .idle
            return [.pasteImageClose(reason: reason), .pastePanelDismiss, .exitPaste]
        default:
            return []
        }
    }

    public private(set) var state: State = .idle

    /// Fixed verbs the user has turned off — a disabled key behaves as
    /// unbound: the keystroke passes to the focused app.
    public var disabledGestures: Set<String> = []

    public init() {}

    public var isIdle: Bool { state == .idle }

    /// The chord: letters under one lode hold compose. The first letter
    /// takes the stage as any summon does; every letter after it, while
    /// lode stays down, joins beside — `lode G B` is Ghostty beside
    /// Brave, `lode G B S` three columns, and lifting lode ends the
    /// phrase. The state it reads is the hand's own thumb, the way shift
    /// is, so nothing about it depends on what is on screen. Digits and
    /// breaths keep their meaning under a hold; only graph summons join.
    /// The one account of lode the engine keeps: see `LodePhase`.
    public private(set) var lode: LodePhase = .up
    /// The last phrase id handed out.
    private var phrases = 0

    /// What an event's flags say of lode: a flags change, from the shell.
    /// (A key says it through `keyDown`'s `held`.) A lift ends the phrase;
    /// a sticky chain finishing after it is a plain summon.
    public mutating func lode(held: Bool) {
        lode = lode.after(.held(held))
    }

    /// The tap was off: lode's release may have fallen in the dark, so the
    /// phrase is over and the next hold is a new one.
    public mutating func lodeLost() {
        lode = lode.after(.lost)
    }
    /// A graph or breath chain is in flight.
    public var isChain: Bool { if case .chain = state { return true } else { return false } }

    /// Abandon whatever is in flight and return to idle, naming the
    /// surfaces that have to come down with it.
    ///
    /// Chains are sticky on purpose — they wait for a letter for as long
    /// as it takes — which is right while the engine is hearing every key,
    /// and wrong the moment it stops. A tap that macOS disabled dropped
    /// the letters that would have completed the chain, so without this
    /// the engine waits forever and swallows everything after it.
    public mutating func reset() -> [EngineEffect] {
        var effects: [EngineEffect] = []
        lode = lode.after(.grammarReset)
        switch state {
        case .idle: return []
        case .chain, .scroll, .scrollAim, .hints, .select: effects = endingEffects(scroll: .reset)
        case .paste, .pastePanel: effects = [.exitPaste]
        case .pasteDoor: effects = [.pasteDoorClose(reason: "reset"), .exitPaste]
        case .pasteImage: effects = [.pasteImageClose(reason: "reset"), .exitPaste]
        case .pasteSave: effects = [.pasteSaveEnd, .exitPaste]
        case .pasteSource: effects = [.pasteSourceClose, .exitPaste]
        case .pasteName: effects = [.pasteNameCommit, .exitPaste]
        case .bring: effects = [.exitBring]
        }
        state = .idle
        return effects
    }

    // MARK: - Trigger classification (pure)

    public enum Trigger {
        case rightCommand, leftCommand
    }

    /// Device-dependent flag bits for the two command keys
    /// (NX_DEVICERCMDKEYMASK / NX_DEVICELCMDKEYMASK).
    public static let rightCommandBit: UInt64 = 0x0010
    public static let leftCommandBit: UInt64 = 0x0008
    public static let meh: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]

    /// Did this event carry the trigger, and is shift held beyond it?
    ///
    /// The trigger is the raw right-command device bit, or the ⌘⌃⌥ ("meh")
    /// form a hyper shim produces. Shift always carries meaning — a shim
    /// must be configured to exclude shift from its output.
    public static func classify(_ flags: CGEventFlags, trigger: Trigger) -> (held: Bool, shift: Bool) {
        let shift = flags.contains(.maskShift)
        switch trigger {
        case .rightCommand:
            let rawRight = flags.contains(.maskCommand) && (flags.rawValue & rightCommandBit) != 0
            return (rawRight || flags.contains(meh), shift)
        case .leftCommand:
            let rawLeft = flags.contains(.maskCommand) && (flags.rawValue & leftCommandBit) != 0
            return (rawLeft || flags.contains(meh), shift)
        }
    }

    /// Shift for a mid-chain letter. Whether lode is still held changes
    /// nothing — classify reads shift straight off the event's flags
    /// either way, so this is that one read, named for the call site.
    public static func chainShift(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskShift)
    }

    // MARK: - Key events

    /// A key release. Only scroll mode cares: direction key-ups whose
    /// key-downs were swallowed are swallowed too.
    public mutating func keyUp(key: String) -> [EngineEffect] {
        if case .scroll = state, ["j", "k", "h", "l"].contains(key) {
            return [.scrollDirectionUp(key)]
        }
        return [.passThrough]
    }

    /// `command` matters inside paste mode, where ⌘label opens a card's
    /// actions, and inside select, where ⌘C takes the anchored word;
    /// every other state ignores it.
    public mutating func keyDown(key: String, held: Bool, shift: Bool,
                                 command: Bool = false, option: Bool = false,
                                 control: Bool = false,
                                 world: EngineWorld) -> [EngineEffect] {
        lode = lode.after(.held(held))
        switch state {
        case .idle:
            // Escape closes a visible cheat sheet, lode or not — the
            // press was aimed at the help, so it never reaches the app.
            if key == "escape", world.cheatVisible {
                return [.dismissCheat]
            }
            guard held else { return [.passThrough] }
            return idlePress(key: key, shift: shift, world: world)
        case .chain(let kind, let letters, let deleting):
            return chainPress(kind: kind, letters: letters, deleting: deleting,
                              key: key, shift: shift, world: world)
        case .scroll:
            return scrollPress(key: key, held: held, shift: shift, world: world)
        case .scrollAim:
            return scrollAimPress(key: key, held: held, shift: shift, command: command,
                                  option: option, world: world)
        case .hints(let sticky):
            return hintsPress(key: key, held: held, shift: shift, control: control,
                              command: command, option: option, sticky: sticky, world: world)
        case .select:
            return selectPress(key: key, held: held, shift: shift, command: command,
                               option: option, world: world)
        case .paste(let searching):
            return pastePress(key: key, held: held, shift: shift, command: command,
                              option: option, control: control, searching: searching, world: world)
        case .pastePanel(let searching):
            return pastePanelPress(key: key, held: held, shift: shift,
                                   searching: searching, world: world)
        case .pasteDoor:
            return pasteDoorPress(key: key, held: held, shift: shift, world: world)
        case .pasteImage(let searching):
            return pasteImagePress(key: key, held: held, shift: shift, command: command,
                                   searching: searching, world: world)
        case .pasteSave(let searching):
            return pasteSavePress(key: key, held: held, shift: shift, command: command,
                                  option: option, searching: searching, world: world)
        case .pasteSource(let searching):
            return pasteSourcePress(key: key, held: held, shift: shift, command: command,
                                    option: option, searching: searching, world: world)
        case .pasteName(let searching):
            return pasteNamePress(key: key, held: held, shift: shift, command: command,
                                  option: option, searching: searching, world: world)
        case .bring(let listing):
            return bringPress(key: key, held: held, shift: shift, command: command,
                              option: option, control: control, listing: listing, world: world)
        }
    }

    // MARK: - Idle

    private mutating func idlePress(key: String, shift: Bool, world: EngineWorld) -> [EngineEffect] {
        var effects: [EngineEffect] = []
        if world.cheatVisible && !(key == "/" && shift) {
            effects.append(.dismissCheat)
        }
        // The cheat sheet rides select's key with shift, and help is the
        // one gesture that must survive every toggle: someone who turned
        // things off deserves the map that says so.
        if disabledGestures.contains(key), !(key == "/" && shift) {
            effects.append(.passThrough)
            return effects
        }
        switch key {
        case "/" where shift:
            // ? exactly — plain / toggles nothing; it enters select below.
            effects.append(.toggleCheat)
        case "/":
            effects.append(.hideBars)
            if world.enterSelect() {
                state = .select
            } else {
                effects.append(.flash("✕ no focused window to select in"))
            }
        case "space":
            let wasVisible = world.searcherVisible
            effects.append(.hideBars)
            if !wasVisible { effects.append(.showSearcher) }
        case "return":
            let wasVisible = world.webBarVisible
            effects.append(.hideBars)
            if !wasVisible { effects.append(.showWebBar) }
        case ".":
            // The draft: `.` speaks, `⇧.` (`>`, the prompt glyph) edits.
            // The period took the frequent verb by measurement — commands,
            // which held it since 0.9.0, ran 2.6 times a day; the pool
            // dictation draws from is an order of magnitude larger, and the
            // ring finger's key goes to the hand that uses it most.
            let door: Draft.Door = shift ? .edit : .speak
            if world.draftVisible {
                effects.append(.draftPosture(door: door))
            } else {
                effects.append(contentsOf: [.hideBars, .showDraft(door: door)])
            }
        case "-":
            // Commands moved off . in 0.26: measured at 2.6 uses a day, it
            // had nothing to unlearn, and the period is freed for the text
            // bar, whose pool is an order of magnitude larger. The dash is
            // the flag character, the app's own verbs.
            let wasVisible = world.commandsBarVisible
            effects.append(.hideBars)
            if !wasVisible { effects.append(.showCommandsBar) }
        case ";":
            effects.append(.hideBars)
            if world.enterHints(sticky: shift) {
                state = .hints(sticky: shift)
            } else {
                effects.append(.flash("✕ no focused window to hint"))
            }
        case ",":
            // The comma waited from 0.20 for this: settings, as ⌘, means
            // it everywhere else on the Mac.
            effects.append(contentsOf: [.hideBars, .openSettings])
        case "`":
            // Scroll's door moved off , in 0.20: the corner key is found
            // blind by the idle left hand while the right thumb holds lode,
            // and the comma is freed to mean settings, as ⌘, does.
            effects.append(.hideBars)
            if world.enterScroll() {
                state = .scroll
                effects.append(contentsOf: [.enterScroll, .scrollGuide])
            } else {
                effects.append(.flash("✕ no focused window to scroll"))
            }
        case "tab":
            if world.searcherVisible { break } // the searcher owns its tab
            if shift {
                // ⇧⇥: the window chooser, where ⇥ alone once led. The
                // list was walked through three times a month; the tabs
                // are what the key means everywhere else on the Mac.
                effects.append(world.hasFocusedApp ? .openWindowChooser : .flash("✕ no focused window"))
            } else if world.editorActive {
                // The editor's lens: it stands while marks remain, so a
                // message with three mistakes is three letters.
                effects.append(.hideBars)
                if world.enterEditor() {
                    state = .hints(sticky: true)
                } else {
                    effects.append(.flash("✓ nothing marked here"))
                }
            } else {
                // The tabs door that once stood here was retired: sixteen
                // presses in thirty-seven days, and click hints letter the
                // same tab buttons. With the editor off the key is the
                // app's, as a switched-off gesture's keys are.
                effects.append(.passThrough)
            }
        case "\\":
            // The key wearing the vertical bar flips the layout — moved
            // off O so the letter can go back to being an address.
            effects.append(.flipOrientation)
        case "left":
            effects.append(.undoLayout)
        case "right":
            effects.append(.redoLayout)
        case "[":
            effects.append(.moveDisplay(direction: -1, beside: shift))
        case "]":
            effects.append(.moveDisplay(direction: 1, beside: shift))
        case "'":
            state = .chain(kind: .breath, letters: [], deleting: false)
            effects.append(.showGuide(kind: .breath, letters: [], deleting: false, note: nil))
        case "0":
            // The number row reads as one sentence: 0 collapses to one
            // window, 1…9 pick among many. A window Lodestar did not summon
            // is left alone until this says "this one" — then it fills the
            // display and becomes a member, addressable like any other.
            // ⇧ joins beside instead of taking over.
            effects.append(world.hasFocusedApp
                ? .maximizeFocused(beside: shift)
                : .flash("✕ no focused window to maximize"))
        case _ where Self.isDigit(key):
            if let digit = Int(key), digit >= 1 {
                effects.append(shift ? .reorder(digit) : .indexJump(digit))
            }
        case _ where Self.isLetter(key):
            graphStep(letters: [key], shift: shift, firstLetter: true, world: world, into: &effects)
        default:
            effects.append(.passThrough)
        }
        return effects
    }

    // MARK: - Chains

    private mutating func chainPress(kind: ChainKind, letters: [String], deleting: Bool,
                                     key: String, shift: Bool, world: EngineWorld) -> [EngineEffect] {
        var effects: [EngineEffect] = []
        switch key {
        case "escape":
            state = .idle
            effects.append(.hideGuide)
        case "delete":
            if kind == .breath {
                let armed = !deleting
                state = .chain(kind: kind, letters: letters, deleting: armed)
                effects.append(.showGuide(kind: kind, letters: letters, deleting: armed, note: nil))
            }
            // Graph chains have nothing to delete — swallowed.
        case "'" where kind == .breath && letters.isEmpty && !deleting:
            // ' ' — the double-tap, update the latest breath.
            react(world.breathUpdateLatest(), kind: kind, letters: letters, deleting: false, into: &effects)
        case _ where Self.isLetter(key):
            switch kind {
            case .graph:
                graphStep(letters: letters + [key], shift: shift, firstLetter: false,
                          world: world, into: &effects)
            case .breath:
                if deleting {
                    reactDeleting(world.breathDelete(letters + [key]), kind: kind,
                                  letters: letters, key: key, into: &effects)
                } else if shift {
                    react(world.breathBind(letters + [key]), kind: kind,
                          letters: letters, deleting: false, into: &effects)
                } else {
                    react(world.breathGo(letters + [key]), kind: kind,
                          letters: letters + [key], deleting: false, into: &effects)
                }
            }
        default:
            // The chain is deliberate: only a completion or Escape ends it.
            // Anything else is swallowed so half-finished chains never leak
            // keystrokes into the focused app.
            break
        }
        return effects
    }

    private mutating func graphStep(letters: [String], shift: Bool, firstLetter: Bool,
                                    world: EngineWorld, into effects: inout [EngineEffect]) {
        switch world.resolveGraph(letters) {
        case .leaf:
            state = .idle
            let fresh = phrases + 1
            let phrase = LodePhase.phrase(summoningIn: lode, fresh: fresh)
            if phrase == .opens(fresh) { phrases = fresh }
            lode = lode.after(.summon(fresh: fresh))
            effects.append(contentsOf: [.hideGuide, .summonGraph(letters: letters, beside: shift || phrase.joins,
                                                                 phrase: phrase)])
        case .deeper:
            state = .chain(kind: .graph, letters: letters, deleting: false)
            effects.append(.showGuide(kind: .graph, letters: letters, deleting: false, note: nil))
        case .miss:
            // An address the coach superseded is not a typo. The hand is
            // reaching for a habit it agreed to give up, so say where the
            // habit went and leave the chain — waiting inside `b` for a
            // letter that is never coming again would strand the user in
            // a mode over a gesture they were told to stop making.
            if let moved = world.supersededBy(letters) {
                state = .idle
                effects.append(contentsOf: [
                    .hideGuide,
                    .flash("✕ That address moved\n\(Self.keyed(Self.display(letters))) is now \(Self.keyed(moved))"),
                ])
            } else if firstLetter {
                // A complete failed gesture, not an abandoned traversal —
                // do not trap the user in a mode over a stray lode+letter.
                state = .idle
                effects.append(contentsOf: [.hideGuide, .flash("✕ \(Self.display(letters)) is not on the graph")])
            } else {
                // A typo mid-traversal: stay put, show the way out.
                let valid = Array(letters.dropLast())
                state = .chain(kind: .graph, letters: valid, deleting: false)
                effects.append(.showGuide(kind: .graph, letters: valid, deleting: false,
                                          note: "✕ \(Self.display(letters)) is not on the graph"))
            }
        }
    }

    private mutating func react(_ result: ChainStep, kind: ChainKind, letters: [String],
                                deleting: Bool, into effects: inout [EngineEffect]) {
        switch result {
        case .done(let flash):
            state = .idle
            effects.append(.hideGuide)
            if let flash { effects.append(.flash(flash)) }
        case .failed(let flash):
            // Stay in the chain: a refused bind or a dead-end path is
            // information, not an exit.
            state = .chain(kind: kind, letters: letters, deleting: deleting)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: deleting, note: flash))
        case .continuing(let hint):
            state = .chain(kind: kind, letters: letters, deleting: false)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: false, note: hint))
        }
    }

    /// While armed for deletion: a miss keeps the valid prefix, exact match
    /// deleted and finished, a prefix keeps collecting (still armed).
    private mutating func reactDeleting(_ result: ChainStep, kind: ChainKind, letters: [String],
                                        key: String, into effects: inout [EngineEffect]) {
        switch result {
        case .done(let flash):
            state = .idle
            effects.append(.hideGuide)
            if let flash { effects.append(.flash(flash)) }
        case .failed(let flash):
            state = .chain(kind: kind, letters: letters, deleting: true)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: true, note: flash))
        case .continuing:
            state = .chain(kind: kind, letters: letters + [key], deleting: true)
            effects.append(.showGuide(kind: kind, letters: letters + [key], deleting: true, note: nil))
        }
    }

    // MARK: - Scroll

    /// Scroll is a lens, not a transaction: its own keys act, Escape or
    /// lode+J closes it, and any other lode verb exits and executes. `/`
    /// opens the aim band, a sub-lens of the same shape.
    private mutating func scrollPress(key: String, held: Bool, shift: Bool,
                                      world: EngineWorld) -> [EngineEffect] {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) { return sheet }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.scrollExit(reason: Self.heldExit(key)), .hideGuide]
            if key != "j" && key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        var effects: [EngineEffect] = []
        if key != "g" { effects.append(.scrollCancelPendingG) }
        switch key {
        case "escape":
            state = .idle
            effects.append(contentsOf: [.scrollExit(reason: .escape), .hideGuide])
        // Shift means "more" across the mode: three times the distance
        // on a direction, the whole page instead of half on d/u, the
        // document's end on g. One modifier, one meaning, no new key.
        case "j", "k", "h", "l":
            effects.append(.scrollDirectionDown(key, fast: shift))
        case "d":
            effects.append(shift ? .scrollFullPage(down: true) : .scrollHalfPage(down: true))
        case "u":
            effects.append(shift ? .scrollFullPage(down: false) : .scrollHalfPage(down: false))
        case "g":
            if shift {
                effects.append(contentsOf: [.scrollCancelPendingG, .scrollToBottom])
            } else {
                effects.append(.scrollTapG)
            }
        // The horizontal ends, vim's names: `0` the left edge, `$` (⇧4)
        // the right. gg and G had the vertical ones; a board or a wide
        // table reached by the aim wanted the other axis finished.
        case "0" where !shift:
            effects.append(.scrollToSide(left: true))
        case "4" where shift:
            effects.append(.scrollToSide(left: false))
        case "/" where !shift:
            // Aim by what the screen says. The pointer is the wheel's
            // address, and a word is the one address every pane already
            // paints: type a few characters of something in the pane to
            // scroll, and the wheel follows the pick. Select's machine,
            // wearing a verb that moves the pointer and never clicks.
            if world.enterScrollAim() {
                state = .scrollAim
                effects.append(.hideGuide)
            } else {
                effects.append(.flash("✕ no focused window to aim in"))
            }
        case "home", "end", "pageup", "pagedown":
            // The page's own scroll keys, which passed when the table had no
            // name for them: a mode about scrolling does not take them away.
            effects.append(.passThrough)
        default:
            break // swallowed — mode discipline
        }
        return effects
    }

    /// The sheet inside a lens: lode ? shows the keys the lens owns and
    /// the lens stays up, and escape while the sheet stands takes the
    /// sheet down and nothing else. Only under lode: a plain ? is a
    /// character wherever typing is, and one door everywhere is the rule
    /// a hand can keep. Nil when the key is the lens's own.
    private func sheetPress(key: String, held: Bool, shift: Bool,
                            world: EngineWorld) -> [EngineEffect]? {
        if key == "/", shift, held { return [.toggleCheat] }
        if !held, key == "escape", world.cheatVisible { return [.dismissCheat] }
        return nil
    }

    /// How a held lode key leaves scroll mode: J and escape are the quiet
    /// way out, the backtick is the toggle, anything else is a verb about
    /// to execute.
    private static func heldExit(_ key: String) -> ScrollExit {
        switch key {
        case "j", "escape": return .lode
        case "`": return .toggle
        default: return .verb
        }
    }

    /// The aim band: select's grammar, with scroll mode waiting behind it.
    /// Escape steps back to scroll; a pick lands and steps back too; any
    /// lode verb ends both and executes, the bargain scroll itself makes.
    private mutating func scrollAimPress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool,
                                         world: EngineWorld) -> [EngineEffect] {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) { return sheet }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.scrollAimEnd, .scrollExit(reason: Self.heldExit(key)),
                                           .hideGuide]
            if key != "j" && key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        switch key {
        case "escape":
            state = .scroll
            return [.scrollAimEnd, .scrollGuide]
        case "delete":
            return [.selectBackspace]
        case "v" where command && !shift && !option:
            return [.selectPaste]
        default:
            switch world.selectKey(key, shift: shift) {
            case .done:
                state = .scroll
                return [.scrollAimEnd, .scrollGuide]
            case .pending:
                return []
            }
        }
    }

    /// A pick landed the pointer off the keystroke — a query typed before
    /// the sensor settled became unique when it did — and the shell says
    /// so. Scroll mode is back; a no-op from any other state.
    public mutating func aimLanded() -> [EngineEffect] {
        guard case .scrollAim = state else { return [] }
        state = .scroll
        return [.scrollAimEnd, .scrollGuide]
    }

    // MARK: - Hints

    /// The editor's lens has finished with the keys: what the hand typed
    /// while a fix landed has been put into the app, and the lens ends. A
    /// no-op from any other state.
    public mutating func lensDone() -> [EngineEffect] {
        guard case .hints = state else { return [] }
        state = .idle
        return [.exitHints]
    }

    /// Hints are a lens like scroll: its own keys act, Escape (or lode ;
    /// again) closes it, any other lode verb exits and executes. Plain
    /// typing belongs to the labels; everything unlabeled is swallowed.
    private mutating func hintsPress(key: String, held: Bool, shift: Bool,
                                     control: Bool, command: Bool, option: Bool,
                                     sticky: Bool,
                                     world: EngineWorld) -> [EngineEffect] {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) { return sheet }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.exitHints]
            if key != ";" && key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        switch key {
        case "escape":
            state = .idle
            return [.exitHints]
        case "delete":
            return [.hintBackspace]
        case "v" where command && !shift && !option:
            // ⌘V aims by what the pasteboard says: an identifier pasted
            // into the search is clicked the way a typed one would be.
            return [.selectPaste]
        default:
            // Every typable key feeds the mode — the pixel door aims by
            // typing what the screen says, and a URL or a count needs its
            // digits and symbols. Unmappable keys die quietly inside.
            switch world.hintType(key, shift: shift, control: control, option: option) {
            case .fired where sticky:
                return [.hintRescan]
            case .fired, .firedFocus:
                // firedFocus ends the mode even in sticky: the fire put
                // focus in a text input, and what the hands type next
                // belongs in it, not in the aim.
                state = .idle
                return [.exitHints]
            case .pending, .ignored:
                return []
            case .handBack:
                state = .idle
                return [.exitHints, .passThrough]
            }
        }
    }

    /// Select is a lens like hints: every key is its own — typed text must
    /// never reach the app underneath — Escape closes it, any other lode
    /// verb exits and executes. Lowercase searches, capitals pick; the
    /// controller reports when a selection landed and the mode ends.
    ///
    /// Plain ⌘C is the one modifier the mode answers to: it takes the word
    /// already anchored, so a single word costs one pick instead of two.
    /// Escape after that first anchor asks the same thing.
    /// Lode is a command key itself, so the gesture is only ever the other
    /// one — `held` has already claimed the lode half above.
    private mutating func selectPress(key: String, held: Bool, shift: Bool,
                                      command: Bool, option: Bool,
                                      world: EngineWorld) -> [EngineEffect] {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) { return sheet }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.exitSelect]
            if key != "/" && key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        switch key {
        case "escape":
            // Leaving after the first anchor is also asking: the word is
            // taken the way ⌘C would take it.
            if world.selectEscapeCopies { world.selectEscapeCopy() }
            state = .idle
            return [.exitSelect]
        case "delete":
            return [.selectBackspace]
        case "c" where command && !shift && !option:
            switch world.selectCopy() {
            case .done:
                state = .idle
                return [.exitSelect]
            case .pending:
                return []
            }
        case "v" where command && !shift && !option:
            // ⌘V searches for what the pasteboard says — the one text on
            // the machine the hand did not have to type.
            return [.selectPaste]
        default:
            switch world.selectKey(key, shift: shift) {
            case .done:
                state = .idle
                return [.exitSelect]
            case .pending:
                return []
            }
        }
    }

    // MARK: - Paste

    /// The clipboard strip. A mode, not a hold: the cards on screen are what
    /// make it unforgettable, and paging or searching needs both hands free.
    /// Its own keys act; escape leaves; any lode verb exits and executes,
    /// the same bargain scroll and hints already make.
    ///
    /// The letter picks the card and the modifier picks the form, the
    /// same in Keep and while searching: bare or `⌥` pastes the text,
    /// `⇧` as copied, `⌃` the reading, `⌘` opens the card's actions.
    /// While searching the letters are the query, so a card needs `⌥` or
    /// `⌃` to be named — keys that never type — and `⏎` takes the best
    /// match in whichever form its modifier says.
    private mutating func pastePress(key: String, held: Bool, shift: Bool, command: Bool,
                                     option: Bool, control: Bool = false, searching: Bool,
                                     world: EngineWorld) -> [EngineEffect] {
        if held {
            // lode ? is the strip's keys, with the strip still up. Any other
            // lode gesture leaves the strip and is read at idle.
            if key == "/", shift { return [.toggleCheat] }
            state = .idle
            var effects: [EngineEffect] = [.exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }

        let action: PasteAction = command ? .panel : control ? .reading : (shift ? .native : .plain)

        // `⇥` opens the list of sources, from Keep or from a search: one
        // list, one choice, never a cycle through the apps.
        if key == "tab", !command {
            state = .pasteSource(searching: searching)
            return [.pasteSourceShow]
        }

        if searching {
            switch key {
            case "escape":
                // Back to the strip, not out of the mode — one escape per
                // thing you opened.
                state = .paste(searching: false)
                return [.pasteSearchEnd]
            case "return":
                // A query nothing answers has no best match, and ⏎ over it
                // is a mis-hit like any other address with no card behind
                // it: the strip would close on nothing pasted and take the
                // query with it.
                guard world.pasteBestMatchExists() else { return [] }
                // ⌘↵ acts on the selected match without leaving: opening a
                // panel and closing the mode in the same breath showed
                // nothing at all.
                if action == .panel {
                    state = .pastePanel(searching: true)
                    return [.pasteSearchCommit(action: .panel), .pastePanelShow]
                }
                if action == .reading, !world.pasteReadingExists(address: nil) { return [] }
                state = .idle
                return [.pasteSearchCommit(action: action), .exitPaste]
            case "delete":
                // The editing shortcuts every macOS field has: ⌘⌫ clears
                // the line, ⌥⌫ takes the last word.
                if command { return [.pasteSearchDelete(.all)] }
                if option { return [.pasteSearchDelete(.word)] }
                return [.pasteSearchDelete(.character)]
            case "left":
                return [.pasteSearchMove(delta: -1)]
            case "right":
                return [.pasteSearchMove(delta: 1)]
            case "v" where command && !shift && !option:
                // ⌘V pastes into the band, as it does into every other
                // input — the pasteboard's text joins the query.
                return [.pasteSearchPaste]
            case "=" where !command && !option && !control && !shift && world.pasteQueryIsEmpty():
                // An empty search turns to your other windows. With words
                // typed, `=` is part of them: `FOO=`, `?id=` are searched for.
                guard world.enterBring(carryingQuery: false) else { return [] }
                state = .bring(listing: false)
                return [.exitPaste]
            // ⌥ says the key is an address rather than a character. The
            // cards wear their chips the whole time you are typing, and
            // this is what makes them true: the fourth match is one
            // keystroke away instead of three presses of an arrow. The
            // verbs are the strip's own — ⌥⇧ pastes as copied, ⌥⌘ opens
            // the card's actions — because it is the same addressing.
            //
            // An address with nothing behind it is swallowed rather than
            // obeyed. A mis-hit must not throw away the query you typed,
            // which is the one thing this mode holds that cannot be had
            // back by pressing the key again.
            //
            // `⌃` names a card too, and asks for its reading: it never
            // types, so it means the same thing here as in Keep.
            case _ where (option || control) && (Self.isLetter(key) || Self.isDigit(key)
                                                 || Clipboard.recentLabels.contains(key)):
                guard world.pasteCardExists(address: key) else { return [] }
                if action == .reading, !world.pasteReadingExists(address: key) { return [] }
                let effect: EngineEffect
                if let slot = Int(key) {
                    effect = .pastePinned(slot: slot, action: action)
                } else {
                    effect = .pasteRecent(label: key, action: action)
                }
                if action == .panel {
                    state = .pastePanel(searching: true)
                    return [effect, .pastePanelShow]
                }
                state = .idle
                return [effect, .exitPaste]
            default:
                // Anything that types a character extends the query: a
                // hyphen, an underscore, a slash, a dot, as much as a
                // letter. What people search a clipboard for is file
                // names, identifiers and commands, and a band that took
                // letters and digits alone could not be typed most of
                // them.
                //
                // ⌘ makes it the app's shortcut rather than a character,
                // and reaching for one means this search is over. ⌘⌫ and
                // ⌘↵ are handled above, being about the search itself.
                guard let typed = Keys.character(for: key, shift: shift) else {
                    return [] // swallowed — mode discipline
                }
                if command {
                    state = .idle
                    return [.exitPaste]
                }
                // `⌃` with a key that names no card types nothing either.
                if control { return [] }
                return [.pasteSearchType(typed)]
            }
        }

        // ⏎ takes the lit card, the latest, exactly as its letter does and
        // in whichever form its modifier says: ⏎ means yes to what is lit,
        // here as in the launcher and in a search.
        if key == "return", let first = Clipboard.recentLabels.first {
            guard world.pasteCardExists(address: first) else { return [] }
            return pastePress(key: first, held: false, shift: shift, command: command, option: option,
                              control: control, searching: false, world: world)
        }

        // ⌘ addressing a card opens its actions; ⌘ anything else says the
        // strip is no longer what you are working in, so it goes away.
        //
        // The keystroke is swallowed rather than passed on. It was aimed at
        // an app that had a clipboard strip over it, and the cost of being
        // wrong is asymmetric: a swallowed ⌘W is a keystroke to repeat, a
        // forwarded one closes a window the user was only trying to get
        // back to.
        // ⌘V with the strip up and no band open is still a paste into an
        // input: the band opens with the pasteboard's text as its query.
        if key == "v", command, !shift, !option {
            state = .paste(searching: true)
            return [.pasteSearchBegin, .pasteSearchPaste]
        }
        // A place the strip draws is not the app's shortcut, though: ⌘ and
        // a label or a keepsake's digit with no card behind it is a
        // mis-hit over the cards, the same as the bare key. It stays and
        // does nothing, where ⌘W, ⌘T and the rest go on closing the strip.
        if command, !world.pasteCardExists(address: key) {
            if Self.isPlace(key) { return [] }
            state = .idle
            return [.exitPaste]
        }

        switch key {
        case "escape" where world.cheatVisible:
            return [.dismissCheat]
        case "escape":
            state = .idle
            return [.exitPaste]
        case "/" where !shift:
            state = .paste(searching: true)
            return [.pasteSearchBegin]
        case "=" where !shift:
            // Bring: the same places, filled from your other windows.
            guard world.enterBring(carryingQuery: false) else { return [] }
            state = .bring(listing: false)
            return [.exitPaste]
        case _ where Self.isDigit(key):
            // Digits address the pinned column; the slots are few and fixed.
            // With ⌘, an unfilled slot has already left the mode above.
            guard let slot = Int(key), slot >= 1, slot <= Clipboard.pinSlots else {
                return []
            }
            // A free keepsake place is drawn as a recess, and pressing it
            // is a mis-hit, not a paste of nothing: closing the strip over
            // it was the commonest way Keep ended with nothing pasted.
            guard world.pasteCardExists(address: key) else { return [] }
            if action == .panel {
                state = .pastePanel(searching: searching)
                return [.pastePinned(slot: slot, action: .panel), .pastePanelShow]
            }
            if action == .reading, !world.pasteReadingExists(address: key) { return [] }
            state = .idle
            return [.pastePinned(slot: slot, action: action), .exitPaste]
        case _ where Self.isLetter(key) || Clipboard.recentLabels.contains(key):
            // A letter outside the alphabet is not a label, and with ⌘ it
            // has already left the mode above. `;` is the row's tenth
            // key, a label like the letters before it.
            guard Clipboard.recentLabels.contains(key) else {
                return []
            }
            // Fewer than eight clips leave labels with no card behind
            // them; the key does nothing rather than ending the strip.
            guard world.pasteCardExists(address: key) else { return [] }
            if action == .panel {
                state = .pastePanel(searching: searching)
                return [.pasteRecent(label: key, action: .panel), .pastePanelShow]
            }
            if action == .reading, !world.pasteReadingExists(address: key) { return [] }
            state = .idle
            return [.pasteRecent(label: key, action: action), .exitPaste]
        default:
            return [] // swallowed — mode discipline
        }
    }

    /// One keypress per action, and escape steps back to the strip rather
    /// than out of the mode — one escape per thing you opened.
    private mutating func pastePanelPress(key: String, held: Bool, shift: Bool,
                                          searching: Bool,
                                          world: EngineWorld) -> [EngineEffect] {
        if held {
            state = .idle
            var effects: [EngineEffect] = [.pastePanelDismiss, .exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        let action: PanelAction?
        switch key {
        case "escape":
            state = .paste(searching: searching)
            return [.pastePanelDismiss]
        case "k":
            // Keep: the clip goes into the free place with its name
            // written for it, ready to change, read by the shell from the
            // panel's card before the panel goes. On a keepsake, `K` lets
            // it go, so the key always says the same thing about keeping.
            if world.pastePanelIsKept() { action = .pin; break }
            state = .pasteName(searching: searching)
            return [.pasteNameBegin(fresh: true), .pastePanelDismiss]
        case "r":
            guard world.pastePanelIsKept() else { return [] }
            state = .pasteName(searching: searching)
            return [.pasteNameBegin(fresh: false), .pastePanelDismiss]
        case "d": action = .delete
        case "x": action = .excludeApp
        // A copy of files: what follows happens in the Finder or the app a
        // file opens in, so the strip goes with the verb.
        case "f" where world.pastePanelIsFiles(),
             "o" where world.pastePanelOpens(),
             "m" where world.pastePanelMovesHere():
            state = .idle
            let verb: PanelAction = key == "f" ? .reveal : key == "o" ? .open : .moveHere
            return [.pastePanelAct(verb), .pastePanelDismiss, .exitPaste]
        case "s":
            // The band becomes the file's name. The panel's card is read
            // by the shell before the panel goes, so the order here is
            // load-bearing.
            state = .pasteSave(searching: searching)
            return [.pasteSaveBegin, .pastePanelDismiss]
        case "e":
            // An image opens large in its own door, and so does one file
            // (a group does not open, as it does not for `O`); the grammar
            // keeps its keys, because there is no draft to feed. A text
            // card opens in the draft, which stands above the strip while
            // the strip waits: the shell feeds the draft until it closes
            // and then says so (`doorClosed`), which is what brings the
            // search band back exactly as it was.
            if world.pastePanelIsImage() || world.pastePanelOpens() {
                state = .pasteImage(searching: searching)
                return [.pasteImageShow, .pastePanelDismiss]
            }
            state = .pasteDoor(searching: searching)
            return [.pastePanelAct(.edit), .pastePanelDismiss]
        default: return []
        }
        state = .paste(searching: searching)
        return [.pastePanelAct(action!), .pastePanelDismiss]
    }

    /// The clip door: the draft owns every unheld key, so only held ones
    /// reach the grammar. `lode .` would open the microphone in any
    /// other draft; this one has none, and says so rather than doing
    /// nothing. Any other lode verb ends the door the way escape would,
    /// takes the strip down with it, and executes — the bargain the
    /// strip already makes.
    private mutating func pasteDoorPress(key: String, held: Bool, shift: Bool,
                                         world: EngineWorld) -> [EngineEffect] {
        guard held else { return [] } // the draft's; swallowed if it reaches here
        if key == "." {
            return shift ? [] : [.flash("✕ The clipboard view has no microphone")]
        }
        state = .idle
        var effects: [EngineEffect] = [.pasteDoorClose(reason: "lode"), .exitPaste]
        if key != "escape" {
            effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
        }
        return effects
    }

    /// The image door: the grammar's own keys, since nothing here is
    /// typed. `esc` and `⏎` step back to the strip; `S` goes on to the
    /// save band with the door gone, because the band lives where the
    /// door stood. A lode verb or a ⌘ chord ends the door and the strip
    /// together and executes — the strip's bargain. Anything else is
    /// swallowed: it was aimed at a card under glass.
    private mutating func pasteImagePress(key: String, held: Bool, shift: Bool,
                                          command: Bool, searching: Bool,
                                          world: EngineWorld) -> [EngineEffect] {
        if held {
            state = .idle
            var effects: [EngineEffect] = [.pasteImageClose(reason: "lode"), .exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        if command {
            state = .idle
            return [.pasteImageClose(reason: "command"), .exitPaste]
        }
        switch key {
        case "escape", "return":
            state = .paste(searching: searching)
            return [.pasteImageClose(reason: key)]
        case "s" where !shift && !world.pasteDoorIsFile():
            // The band is read from the door's card before the door goes.
            // A file in the door is not saved: it is already a file.
            state = .pasteSave(searching: searching)
            return [.pasteSaveBegin, .pasteImageClose(reason: "save")]
        case "h", "j", "k", "l":
            return [.pasteImageMove(key: key, fast: shift)]
        case "=":
            // `+` is a shifted `=`; both zoom in, so the hand need not
            // hold shift for the key it reads as plus.
            return [.pasteImageZoom(in: true)]
        case "-":
            return [.pasteImageZoom(in: false)]
        default:
            return []
        }
    }

    /// The save band: the search's grammar with one job. Every character
    /// the keyboard types is part of a name — slashes and dots most of
    /// all, since a path is made of them — `⏎` writes, `esc` steps back,
    /// and the editing chords every macOS field has apply.
    private mutating func pasteSavePress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool, searching: Bool,
                                         world: EngineWorld) -> [EngineEffect] {
        if held {
            state = .idle
            var effects: [EngineEffect] = [.pasteSaveEnd, .exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        switch key {
        case "escape":
            state = .paste(searching: searching)
            return [.pasteSaveEnd]
        case "return":
            state = .paste(searching: searching)
            return [.pasteSaveCommit]
        case "delete":
            if command { return [.pasteSaveDelete(.all)] }
            if option { return [.pasteSaveDelete(.word)] }
            return [.pasteSaveDelete(.character)]
        case "v" where command && !shift && !option:
            return [.pasteSavePaste]
        default:
            guard let typed = Keys.character(for: key, shift: shift) else { return [] }
            if command {
                state = .idle
                return [.pasteSaveEnd, .exitPaste]
            }
            return [.pasteSaveType(typed)]
        }
    }

    /// The list of source apps: a field of its own over an alphabetical
    /// list. Typing narrows it, the arrows move the choice, `⏎` filters
    /// the clips to the chosen app and the search takes over with its
    /// query as it was, `esc` and `⇥` close the list and change nothing.
    private mutating func pasteSourcePress(key: String, held: Bool, shift: Bool,
                                           command: Bool, option: Bool, searching: Bool,
                                           world: EngineWorld) -> [EngineEffect] {
        if held {
            state = .idle
            var effects: [EngineEffect] = [.pasteSourceClose, .exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        switch key {
        case "escape", "tab":
            state = .paste(searching: searching)
            return [.pasteSourceClose]
        case "return":
            state = .paste(searching: true)
            return [.pasteSourcePick]
        case "up":
            return [.pasteSourceMove(delta: -1)]
        case "down":
            return [.pasteSourceMove(delta: 1)]
        case "delete":
            if command { return [.pasteSourceDelete(.all)] }
            if option { return [.pasteSourceDelete(.word)] }
            return [.pasteSourceDelete(.character)]
        default:
            guard !command, let typed = Keys.character(for: key, shift: shift) else { return [] }
            return [.pasteSourceType(typed)]
        }
    }

    /// A keepsake's name, written in its place: the save band's grammar,
    /// plus `⌘1`–`⌘4` to move it to another place, trading with what is
    /// there. `⏎` keeps the name, `esc` takes the change back.
    private mutating func pasteNamePress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool, searching: Bool,
                                         world: EngineWorld) -> [EngineEffect] {
        if held {
            state = .idle
            var effects: [EngineEffect] = [.pasteNameCommit, .exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        switch key {
        case "escape":
            state = .paste(searching: searching)
            return [.pasteNameCancel]
        case "return":
            state = .paste(searching: searching)
            return [.pasteNameCommit]
        case "delete":
            if command { return [.pasteNameDelete(.all)] }
            if option { return [.pasteNameDelete(.word)] }
            return [.pasteNameDelete(.character)]
        case "v" where command && !shift && !option:
            return [.pasteNamePaste]
        case _ where command && Self.isDigit(key):
            guard let slot = Int(key), slot >= 1, slot <= Clipboard.pinSlots else { return [] }
            return [.pasteNameMove(slot: slot)]
        default:
            guard !command, let typed = Keys.character(for: key, shift: shift) else { return [] }
            return [.pasteNameType(typed)]
        }
    }

    // MARK: - Bring

    /// Bring is a search from its first key: every character is the
    /// query, so a card is named by `⌥` and its letter, which never types,
    /// and `⏎` takes the best match. `⇧` asks for the whole line. `esc`
    /// steps back to Keep and any lode verb leaves; with the list of apps
    /// open its own field takes the typing.
    private mutating func bringPress(key: String, held: Bool, shift: Bool, command: Bool,
                                     option: Bool, control: Bool, listing: Bool,
                                     world: EngineWorld) -> [EngineEffect] {
        if held {
            if key == "/", shift { return [.toggleCheat] }
            state = .idle
            var effects: [EngineEffect] = [.exitBring]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }
        if listing {
            switch key {
            case "escape", "tab":
                state = .bring(listing: false)
                return [.bringSourceClose]
            case "return":
                state = .bring(listing: false)
                return [.bringSourcePick]
            case "up": return [.bringSourceMove(delta: -1)]
            case "down": return [.bringSourceMove(delta: 1)]
            case "delete":
                if command { return [.bringSourceDelete(.all)] }
                if option { return [.bringSourceDelete(.word)] }
                return [.bringSourceDelete(.character)]
            default:
                guard !command, let typed = Keys.character(for: key, shift: shift) else { return [] }
                return [.bringSourceType(typed)]
            }
        }
        switch key {
        case "escape":
            if world.cheatVisible { return [.dismissCheat] }
            // Back to Keep, the door Bring was opened from: one escape per
            // thing opened.
            if world.enterPaste() {
                state = .paste(searching: false)
                return [.exitBring, .enterPaste]
            }
            state = .idle
            return [.exitBring]
        case "return":
            // Nothing found yet, often because the windows are still being
            // read: the words stay, and so does Bring.
            guard world.bringCardExists(Clipboard.recentLabels[0]) else {
                return [.flash("⌂ nothing to bring yet")]
            }
            state = .idle
            return [.bringCommit(line: shift), .exitBring]
        case "tab" where !command:
            state = .bring(listing: true)
            return [.bringSourceShow]
        case "delete":
            if command { return [.bringDelete(.all)] }
            if option { return [.bringDelete(.word)] }
            return [.bringDelete(.character)]
        case "v" where command && !shift && !option:
            return [.bringPaste]
        case _ where option && Clipboard.recentLabels.contains(key):
            guard world.bringCardExists(key) else { return [] }
            state = .idle
            return [.bringPick(label: key, line: shift), .exitBring]
        default:
            if command {
                state = .idle
                return [.exitBring]
            }
            guard !option, !control, let typed = Keys.character(for: key, shift: shift) else { return [] }
            return [.bringType(typed)]
        }
    }

    // MARK: - Small helpers

    static func isLetter(_ name: String) -> Bool {
        name.count == 1 && name.first!.isLetter
    }

    static func isDigit(_ name: String) -> Bool {
        name.count == 1 && name.first!.isNumber
    }

    /// A key the strip draws a place for: one of the recents' labels, or a
    /// keepsake's digit. Whether a card stands there is the world's to say.
    static func isPlace(_ key: String) -> Bool {
        if Clipboard.recentLabels.contains(key) { return true }
        guard let slot = Int(key) else { return false }
        return slot >= 1 && slot <= Clipboard.pinSlots
    }

    static func display(_ letters: [String]) -> String {
        letters.joined(separator: " ")
    }

    /// An address as a flash writes it, its keys drawn: `[lode][B][X]`.
    static func keyed(_ display: String) -> String {
        "[lode]" + display.split(separator: " ").map { "[\($0)]" }.joined()
    }
}
