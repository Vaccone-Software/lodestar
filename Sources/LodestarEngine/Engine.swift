import CoreGraphics
import LodestarClipboard
import LodestarCore
import LodestarText
import LodestarWindows

public enum ChainKind: String, Equatable {
    case graph, breath
}

public enum ChainStep: Equatable {
    case done(flash: String?)
    case continuing(hint: String?)
    case failed(flash: String)
}

public enum GraphResolution: Equatable {
    case leaf, deeper, miss
}

public enum PasteAction: Equatable {
    case plain
    case native
    case reading
    case panel
}

public enum EngineEffect: Equatable {
    case passThrough
    case exitHints
    case hintBackspace
    case hintRescan
    case exitSelect
    case selectBackspace
    case selectPaste
    case dismissCheat
    case toggleCheat
    case hideBars
    case showSearcher
    case showWebBar
    case showCommandsBar
    case showDraft(door: Draft.Door)
    case draftPosture(door: Draft.Door)
    case openWindowChooser
    case askEditor
    case offerLetter([String])
    case showLetters
    case maximizeFocused(beside: Bool)
    case enterScroll
    case scrollGuide
    case scrollExit(reason: ScrollExit = .verb)
    case scrollDirectionDown(String, fast: Bool)
    case scrollDirectionUp(String)
    case scrollHalfPage(down: Bool)
    case scrollFullPage(down: Bool)
    case scrollTapG
    case scrollToBottom
    case scrollToSide(left: Bool)
    case scrollCancelPendingG
    case scrollAimEnd
    case openSettings
    case flipOrientation
    case undoLayout
    case redoLayout
    case indexJump(Int)
    case reorder(Int)
    case moveDisplay(direction: Int, beside: Bool)
    case summonGraph(letters: [String], beside: Bool, phrase: LodePhase.Phrase)
    case flash(String)
    case showGuide(kind: ChainKind, letters: [String], deleting: Bool, note: String?)
    case hideGuide
    case enterPaste
    case exitPaste
    case pasteRecent(label: String, action: PasteAction)
    case pastePinned(slot: Int, action: PasteAction)
    case pasteSearchBegin
    case pasteSearchType(String)
    case pasteSearchPaste
    case pasteSearchDelete(SearchDeletion)
    case pasteSearchMove(delta: Int)
    case pasteSearchCommit(action: PasteAction)
    case pastePanelShow
    case pastePanelDismiss
    case pastePanelAct(PanelAction)
    case pasteImageShow
    case pasteImageClose(reason: String)
    case pasteImageMove(key: String, fast: Bool)
    case pasteImageZoom(in: Bool)
    case pasteSaveBegin
    case pasteSaveType(String)
    case pasteSaveDelete(SearchDeletion)
    case pasteSavePaste
    case pasteSaveCommit
    case pasteSaveEnd
    case pasteSourceShow
    case pasteSourceType(String)
    case pasteSourceDelete(SearchDeletion)
    case pasteSourceMove(delta: Int)
    case pasteSourcePick
    case pasteSourceClose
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
    case pasteNameBegin(fresh: Bool)
    case pasteNameType(String)
    case pasteNameDelete(SearchDeletion)
    case pasteNamePaste
    case pasteNameMove(slot: Int)
    case pasteNameCommit
    case pasteNameCancel
    case pasteDoorClose(reason: String)
}

public extension EngineEffect {
    var claimsSurface: Bool {
        switch self {
        case .showSearcher, .showWebBar, .showCommandsBar, .showDraft, .openWindowChooser,
             .offerLetter, .showLetters, .enterPaste, .toggleCheat, .showGuide, .scrollGuide, .hideBars,
             .hideGuide:
            true
        default:
            false
        }
    }
}

public enum ScrollExit: String, Equatable {
    case escape, lode, verb, toggle, click, wheel, reset
}

public enum SearchDeletion: Equatable {
    case character, word, all
}

public enum PanelAction: Equatable {
    case pin, delete, excludeApp
    case reveal, open, moveHere
    case edit
}

public protocol EngineWorld: AnyObject {
    func resolveGraph(_ letters: [String]) -> GraphResolution
    func supersededBy(_ letters: [String]) -> String?
    func breathGo(_ letters: [String]) -> ChainStep
    func breathBind(_ letters: [String]) -> ChainStep
    func breathDelete(_ letters: [String]) -> ChainStep
    func breathUpdateLatest() -> ChainStep
    var lettersVisible: Bool { get }
    func enterScroll() -> Bool
    func enterScrollAim() -> Bool
    func enterHints() -> Bool
    var editorActive: Bool { get }
    var editorAwaitsAnswer: Bool { get }
    func enterEditor() -> Bool
    func enterPaste() -> Bool
    var historyNotice: String? { get }
    func pasteCardExists(address: String) -> Bool
    func pastePanelIsImage() -> Bool
    func pastePanelIsKept() -> Bool
    func pastePanelIsFiles() -> Bool
    func pastePanelOpens() -> Bool
    func pasteDoorIsFile() -> Bool
    func pastePanelMovesHere() -> Bool
    func hintType(_ letter: String, shift: Bool, control: Bool) -> HintStep
    func hintType(_ letter: String, shift: Bool, control: Bool, option: Bool) -> HintStep
    func enterSelect() -> Bool
    func enterBring(carryingQuery: Bool) -> Bool
    func pasteQueryIsEmpty() -> Bool
    func bringCardExists(_ label: String) -> Bool
    func pasteReadingExists(address: String?) -> Bool
    func pasteBestMatchExists() -> Bool
    func selectKey(_ key: String, shift: Bool, option: Bool) -> SelectStep
    func selectCopy() -> SelectStep
    var selectEscapeCopies: Bool { get }
    func selectEscapeCopy()
    var searcherVisible: Bool { get }
    var webBarVisible: Bool { get }
    var commandsBarVisible: Bool { get }
    var draftVisible: Bool { get }
    var cheatVisible: Bool { get }
    var hasFocusedApp: Bool { get }
}

public extension EngineWorld {
    var editorActive: Bool {
        false
    }

    var editorAwaitsAnswer: Bool {
        false
    }

    func enterEditor() -> Bool {
        false
    }

    func pastePanelIsKept() -> Bool {
        false
    }

    func pastePanelIsFiles() -> Bool {
        false
    }

    func pastePanelOpens() -> Bool {
        false
    }

    func pasteDoorIsFile() -> Bool {
        false
    }

    func pastePanelMovesHere() -> Bool {
        false
    }

    func hintType(_ letter: String, shift: Bool, control: Bool, option _: Bool) -> HintStep {
        hintType(letter, shift: shift, control: control)
    }

    func enterBring(carryingQuery _: Bool) -> Bool {
        false
    }

    func bringCardExists(_: String) -> Bool {
        true
    }

    func pasteQueryIsEmpty() -> Bool {
        true
    }

    func pasteReadingExists(address _: String?) -> Bool {
        true
    }

    func pasteBestMatchExists() -> Bool {
        true
    }

    var historyNotice: String? {
        nil
    }
}

public struct EngineCore {
    public enum State: Equatable {
        case idle
        case chain(kind: ChainKind, letters: [String], deleting: Bool)
        case scroll
        case scrollAim
        case hints
        case select
        case paste(searching: Bool)
        case pastePanel(searching: Bool)
        case pasteDoor(searching: Bool)
        case pasteImage(searching: Bool)
        case pasteSave(searching: Bool)
        case pasteSource(searching: Bool)
        case pasteName(searching: Bool)
        case bring(listing: Bool)
    }

    public mutating func doorClosed() {
        switch state {
        case let .pasteDoor(searching), let .pasteImage(searching):
            state = .paste(searching: searching)
        default:
            break
        }
    }

    public mutating func dismissPastePanel() {
        if case let .pastePanel(searching) = state {
            state = .paste(searching: searching)
        }
    }

    public mutating func openPaste(world: EngineWorld) -> [EngineEffect] {
        switch state {
        case .paste, .pastePanel:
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
            state = .idle
            return [.pasteNameCommit, .exitPaste]
        default:
            break
        }
        if case .bring = state {
            state = .idle
            return [.exitBring]
        }
        guard world.enterPaste() else { return [.flash(world.historyNotice ?? "⌂ nothing copied yet")] }
        let ending = endingEffects(scroll: .verb)
        state = .paste(searching: false)
        return ending + [.hideBars, .enterPaste]
    }

    private func endingEffects(scroll reason: ScrollExit) -> [EngineEffect] {
        switch state {
        case .chain: [.hideGuide]
        case .scroll: [.scrollExit(reason: reason), .hideGuide]
        case .scrollAim: [.scrollAimEnd, .scrollExit(reason: reason), .hideGuide]
        case .hints: [.exitHints]
        case .select: [.exitSelect]
        default: []
        }
    }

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

    public var disabledGestures: Set<String> = []

    public init() {}

    public var isIdle: Bool {
        state == .idle
    }

    public private(set) var lode: LodePhase = .up
    private var phrases = 0

    public mutating func lode(held: Bool) {
        lode = lode.after(.held(held))
    }

    public mutating func lodeLost() {
        lode = lode.after(.lost)
    }

    public var isChain: Bool {
        if case .chain = state {
            true
        } else {
            false
        }
    }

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

    public enum Trigger: Sendable {
        case rightCommand, leftCommand
    }

    public static let rightCommandBit: UInt64 = 0x0010
    public static let leftCommandBit: UInt64 = 0x0008
    public static let meh: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]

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

    public static func chainShift(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskShift)
    }

    public mutating func keyUp(key: String) -> [EngineEffect] {
        if case .scroll = state, ["j", "k", "h", "l"].contains(key) {
            return [.scrollDirectionUp(key)]
        }
        return [.passThrough]
    }

    public mutating func keyDown(key: String, held: Bool, shift: Bool,
                                 command: Bool = false, option: Bool = false,
                                 control: Bool = false,
                                 world: EngineWorld) -> [EngineEffect]
    {
        lode = lode.after(.held(held))
        switch state {
        case .idle:
            if key == "escape", world.cheatVisible {
                return [.dismissCheat]
            }
            guard held else { return [.passThrough] }
            return idlePress(key: key, shift: shift, world: world)
        case let .chain(kind, letters, deleting):
            if kind == .breath, let sheet = sheetPress(key: key, held: held, shift: shift, world: world) {
                return sheet
            }
            return chainPress(kind: kind, letters: letters, deleting: deleting,
                              key: key, shift: shift, world: world)
        case .scroll:
            return scrollPress(key: key, held: held, shift: shift, world: world)
        case .scrollAim:
            return scrollAimPress(key: key, held: held, shift: shift, command: command,
                                  option: option, world: world)
        case .hints:
            return hintsPress(key: key, held: held, shift: shift, control: control,
                              command: command, option: option, world: world)
        case .select:
            return selectPress(key: key, held: held, shift: shift, command: command,
                               option: option, world: world)
        case let .paste(searching):
            return pastePress(key: key, held: held, shift: shift, command: command,
                              option: option, control: control, searching: searching, world: world)
        case let .pastePanel(searching):
            return pastePanelPress(key: key, held: held, shift: shift,
                                   searching: searching, world: world)
        case .pasteDoor:
            return pasteDoorPress(key: key, held: held, shift: shift, world: world)
        case let .pasteImage(searching):
            return pasteImagePress(key: key, held: held, shift: shift, command: command,
                                   searching: searching, world: world)
        case let .pasteSave(searching):
            return pasteSavePress(key: key, held: held, shift: shift, command: command,
                                  option: option, searching: searching, world: world)
        case let .pasteSource(searching):
            return pasteSourcePress(key: key, held: held, shift: shift, command: command,
                                    option: option, searching: searching, world: world)
        case let .pasteName(searching):
            return pasteNamePress(key: key, held: held, shift: shift, command: command,
                                  option: option, searching: searching, world: world)
        case let .bring(listing):
            return bringPress(key: key, held: held, shift: shift, command: command,
                              option: option, control: control, listing: listing, world: world)
        }
    }

    private mutating func idlePress(key: String, shift: Bool, world: EngineWorld) -> [EngineEffect] {
        var effects: [EngineEffect] = []
        if world.cheatVisible, !(key == "/" && shift) {
            effects.append(.dismissCheat)
        }
        if disabledGestures.contains(key), !(key == "/" && shift) {
            effects.append(.passThrough)
            return effects
        }
        switch key {
        case "/" where shift:
            effects.append(.toggleCheat)
        case "/":
            effects.append(.hideBars)
            if world.enterSelect() {
                state = .select
            } else {
                effects.append(.flash("✕ No window in front to select in"))
            }
        case "space":
            let wasVisible = world.searcherVisible
            effects.append(.hideBars)
            if !wasVisible {
                effects.append(.showSearcher)
            }
        case "return":
            let wasVisible = world.webBarVisible
            effects.append(.hideBars)
            if !wasVisible {
                effects.append(.showWebBar)
            }
        case ".":
            let door: Draft.Door = shift ? .edit : .speak
            if world.draftVisible {
                effects.append(.draftPosture(door: door))
            } else {
                effects.append(contentsOf: [.hideBars, .showDraft(door: door)])
            }
        case "-":
            let wasVisible = world.commandsBarVisible
            effects.append(.hideBars)
            if !wasVisible {
                effects.append(.showCommandsBar)
            }
        case ";":
            effects.append(.hideBars)
            if world.enterHints() {
                state = .hints
            } else {
                effects.append(.flash("✕ No window in front to click in"))
            }
        case ",":
            effects.append(contentsOf: [.hideBars, .openSettings])
        case "`":
            effects.append(.hideBars)
            if world.enterScroll() {
                state = .scroll
                effects.append(contentsOf: [.enterScroll, .scrollGuide])
            } else {
                effects.append(.flash("✕ No window in front to scroll"))
            }
        case "tab":
            if world.searcherVisible {
                break
            }
            if shift {
                effects.append(world.hasFocusedApp ? .openWindowChooser : .flash("✕ No window in front"))
            } else if world.editorActive {
                effects.append(.hideBars)
                if world.enterEditor() {
                    state = .hints
                } else {
                    effects.append(.flash("✓ Nothing marked here"))
                }
            } else if world.editorAwaitsAnswer {
                effects.append(contentsOf: [.hideBars, .askEditor])
            } else {
                effects.append(.passThrough)
            }
        case "=":
            let wasVisible = world.lettersVisible
            effects.append(.hideBars)
            if !wasVisible {
                effects.append(.showLetters)
            }
        case "\\":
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
            effects.append(world.hasFocusedApp
                ? .maximizeFocused(beside: shift)
                : .flash("✕ No window in front to fill the screen"))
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

    private mutating func chainPress(kind: ChainKind, letters: [String], deleting: Bool,
                                     key: String, shift: Bool, world: EngineWorld) -> [EngineEffect]
    {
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
        case "'" where kind == .breath && letters.isEmpty && !deleting:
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
                    let step = world.breathGo(letters + [key])
                    if case .failed = step {
                        react(step, kind: kind, letters: letters, deleting: false, into: &effects)
                    } else {
                        react(step, kind: kind, letters: letters + [key], deleting: false, into: &effects)
                    }
                }
            }
        default:
            break
        }
        return effects
    }

    private mutating func graphStep(letters: [String], shift: Bool, firstLetter: Bool,
                                    world: EngineWorld, into effects: inout [EngineEffect])
    {
        switch world.resolveGraph(letters) {
        case .leaf:
            state = .idle
            let fresh = phrases + 1
            let phrase = LodePhase.phrase(summoningIn: lode, fresh: fresh)
            if phrase == .opens(fresh) {
                phrases = fresh
            }
            lode = lode.after(.summon(fresh: fresh))
            effects.append(contentsOf: [.hideGuide, .summonGraph(letters: letters, beside: shift || phrase.joins,
                                                                 phrase: phrase)])
        case .deeper:
            state = .chain(kind: .graph, letters: letters, deleting: false)
            effects.append(.showGuide(kind: .graph, letters: letters, deleting: false, note: nil))
        case .miss:
            if let moved = world.supersededBy(letters) {
                state = .idle
                effects.append(contentsOf: [
                    .hideGuide,
                    .flash("✕ That letter moved\n\(Self.keyed(Self.display(letters))) is now \(Self.keyed(moved))"),
                ])
            } else if firstLetter {
                state = .idle
                effects.append(contentsOf: [.hideGuide, .hideBars, .offerLetter(letters)])
            } else {
                let valid = Array(letters.dropLast())
                state = .chain(kind: .graph, letters: valid, deleting: false)
                effects.append(.showGuide(kind: .graph, letters: valid, deleting: false,
                                          note: "✕ No app on \(Self.display(letters)) yet\nStar and equals changes your letters"))
            }
        }
    }

    private mutating func react(_ result: ChainStep, kind: ChainKind, letters: [String],
                                deleting: Bool, into effects: inout [EngineEffect])
    {
        switch result {
        case let .done(flash):
            state = .idle
            effects.append(.hideGuide)
            if let flash {
                effects.append(.flash(flash))
            }
        case let .failed(flash):
            state = .chain(kind: kind, letters: letters, deleting: deleting)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: deleting, note: flash))
        case let .continuing(hint):
            state = .chain(kind: kind, letters: letters, deleting: false)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: false, note: hint))
        }
    }

    private mutating func reactDeleting(_ result: ChainStep, kind: ChainKind, letters: [String],
                                        key: String, into effects: inout [EngineEffect])
    {
        switch result {
        case let .done(flash):
            state = .idle
            effects.append(.hideGuide)
            if let flash {
                effects.append(.flash(flash))
            }
        case let .failed(flash):
            state = .chain(kind: kind, letters: letters, deleting: true)
            effects.append(.showGuide(kind: kind, letters: letters, deleting: true, note: flash))
        case .continuing:
            state = .chain(kind: kind, letters: letters + [key], deleting: true)
            effects.append(.showGuide(kind: kind, letters: letters + [key], deleting: true, note: nil))
        }
    }

    private mutating func scrollPress(key: String, held: Bool, shift: Bool,
                                      world: EngineWorld) -> [EngineEffect]
    {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) {
            return sheet
        }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.scrollExit(reason: Self.heldExit(key)), .hideGuide]
            if key != "j", key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        var effects: [EngineEffect] = []
        if key != "g" {
            effects.append(.scrollCancelPendingG)
        }
        switch key {
        case "escape":
            state = .idle
            effects.append(contentsOf: [.scrollExit(reason: .escape), .hideGuide])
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
        case "0" where !shift:
            effects.append(.scrollToSide(left: true))
        case "4" where shift:
            effects.append(.scrollToSide(left: false))
        case "/" where !shift:
            if world.enterScrollAim() {
                state = .scrollAim
                effects.append(.hideGuide)
            } else {
                effects.append(.flash("✕ No window in front to scroll"))
            }
        case "home", "end", "pageup", "pagedown":
            effects.append(.passThrough)
        default:
            break
        }
        return effects
    }

    private func sheetPress(key: String, held: Bool, shift: Bool,
                            world: EngineWorld) -> [EngineEffect]?
    {
        if key == "/", shift, held {
            return [.toggleCheat]
        }
        if !held, key == "escape", world.cheatVisible {
            return [.dismissCheat]
        }
        return nil
    }

    private static func heldExit(_ key: String) -> ScrollExit {
        switch key {
        case "j", "escape": .lode
        case "`": .toggle
        default: .verb
        }
    }

    private mutating func scrollAimPress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool,
                                         world: EngineWorld) -> [EngineEffect]
    {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) {
            return sheet
        }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.scrollAimEnd, .scrollExit(reason: Self.heldExit(key)),
                                           .hideGuide]
            if key != "j", key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        switch key {
        case "escape":
            state = .idle
            return [.scrollAimEnd, .scrollExit(reason: .escape), .hideGuide]
        case "delete":
            return [.selectBackspace]
        case "v" where command && !shift && !option:
            return [.selectPaste]
        default:
            switch world.selectKey(key, shift: shift, option: option) {
            case .done:
                state = .scroll
                return [.scrollAimEnd, .scrollGuide]
            case .pending:
                return []
            }
        }
    }

    public mutating func aimLanded() -> [EngineEffect] {
        guard case .scrollAim = state else { return [] }
        state = .scroll
        return [.scrollAimEnd, .scrollGuide]
    }

    public mutating func lensDone() -> [EngineEffect] {
        switch state {
        case .hints:
            state = .idle
            return [.exitHints]
        case .select:
            state = .idle
            return [.exitSelect]
        default:
            return []
        }
    }

    private mutating func hintsPress(key: String, held: Bool, shift: Bool,
                                     control: Bool, command: Bool, option: Bool,
                                     world: EngineWorld) -> [EngineEffect]
    {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) {
            return sheet
        }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.exitHints]
            if key != ";", key != "escape" {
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
            return [.selectPaste]
        default:
            switch world.hintType(key, shift: shift, control: control, option: option) {
            case .firedStaying:
                return [.hintRescan]
            case .fired, .firedFocus:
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

    private mutating func selectPress(key: String, held: Bool, shift: Bool,
                                      command: Bool, option: Bool,
                                      world: EngineWorld) -> [EngineEffect]
    {
        if let sheet = sheetPress(key: key, held: held, shift: shift, world: world) {
            return sheet
        }
        if held {
            state = .idle
            var effects: [EngineEffect] = [.exitSelect]
            if key != "/", key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            } else if world.cheatVisible {
                effects.append(.dismissCheat)
            }
            return effects
        }
        switch key {
        case "escape":
            if world.selectEscapeCopies {
                world.selectEscapeCopy()
            }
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
            return [.selectPaste]
        default:
            switch world.selectKey(key, shift: shift, option: option) {
            case .done:
                state = .idle
                return [.exitSelect]
            case .pending:
                return []
            }
        }
    }

    private mutating func pastePress(key: String, held: Bool, shift: Bool, command: Bool,
                                     option: Bool, control: Bool = false, searching: Bool,
                                     world: EngineWorld) -> [EngineEffect]
    {
        if held {
            if key == "/", shift {
                return [.toggleCheat]
            }
            state = .idle
            var effects: [EngineEffect] = [.exitPaste]
            if key != "escape" {
                effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
            }
            return effects
        }

        let action: PasteAction = command ? .panel : control ? .reading : (shift ? .native : .plain)

        if key == "tab", !command {
            state = .pasteSource(searching: searching)
            return [.pasteSourceShow]
        }

        if searching {
            switch key {
            case "escape" where world.cheatVisible:
                return [.dismissCheat]
            case "escape":
                state = .idle
                return [.exitPaste]
            case "return":
                guard world.pasteBestMatchExists() else { return [] }
                if action == .panel {
                    state = .pastePanel(searching: true)
                    return [.pasteSearchCommit(action: .panel), .pastePanelShow]
                }
                if action == .reading, !world.pasteReadingExists(address: nil) {
                    return []
                }
                state = .idle
                return [.pasteSearchCommit(action: action), .exitPaste]
            case "delete":
                if command {
                    return [.pasteSearchDelete(.all)]
                }
                if option {
                    return [.pasteSearchDelete(.word)]
                }
                return [.pasteSearchDelete(.character)]
            case "left":
                return [.pasteSearchMove(delta: -1)]
            case "right":
                return [.pasteSearchMove(delta: 1)]
            case "v" where command && !shift && !option:
                return [.pasteSearchPaste]
            case "=" where !command && !option && !control && !shift && world.pasteQueryIsEmpty():
                guard world.enterBring(carryingQuery: false) else { return [] }
                state = .bring(listing: false)
                return [.exitPaste]
            case _ where (option || control) && (Self.isLetter(key) || Self.isDigit(key)
                     || Clipboard.recentLabels.contains(key)):
                guard world.pasteCardExists(address: key) else { return [] }
                if action == .reading, !world.pasteReadingExists(address: key) {
                    return []
                }
                let effect: EngineEffect = if let slot = Int(key) {
                    .pastePinned(slot: slot, action: action)
                } else {
                    .pasteRecent(label: key, action: action)
                }
                if action == .panel {
                    state = .pastePanel(searching: true)
                    return [effect, .pastePanelShow]
                }
                state = .idle
                return [effect, .exitPaste]
            default:
                guard let typed = Keys.character(for: key, shift: shift) else {
                    return []
                }
                if command {
                    state = .idle
                    return [.exitPaste]
                }
                if control {
                    return []
                }
                return [.pasteSearchType(typed)]
            }
        }

        if key == "return", let first = Clipboard.recentLabels.first {
            guard world.pasteCardExists(address: first) else { return [] }
            return pastePress(key: first, held: false, shift: shift, command: command, option: option,
                              control: control, searching: false, world: world)
        }

        if key == "v", command, !shift, !option {
            state = .paste(searching: true)
            return [.pasteSearchBegin, .pasteSearchPaste]
        }
        if command, !world.pasteCardExists(address: key) {
            if Self.isPlace(key) {
                return []
            }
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
            guard world.enterBring(carryingQuery: false) else { return [] }
            state = .bring(listing: false)
            return [.exitPaste]
        case _ where Self.isDigit(key):
            guard let slot = Int(key), slot >= 1, slot <= Clipboard.pinSlots, world.pasteCardExists(address: key) else { return [] }
            if action == .panel {
                state = .pastePanel(searching: searching)
                return [.pastePinned(slot: slot, action: .panel), .pastePanelShow]
            }
            if action == .reading, !world.pasteReadingExists(address: key) {
                return []
            }
            state = .idle
            return [.pastePinned(slot: slot, action: action), .exitPaste]
        case _ where Self.isLetter(key) || Clipboard.recentLabels.contains(key):
            guard Clipboard.recentLabels.contains(key), world.pasteCardExists(address: key) else { return [] }
            if action == .panel {
                state = .pastePanel(searching: searching)
                return [.pasteRecent(label: key, action: .panel), .pastePanelShow]
            }
            if action == .reading, !world.pasteReadingExists(address: key) {
                return []
            }
            state = .idle
            return [.pasteRecent(label: key, action: action), .exitPaste]
        default:
            return []
        }
    }

    private mutating func pastePanelPress(key: String, held: Bool, shift: Bool,
                                          searching: Bool,
                                          world: EngineWorld) -> [EngineEffect]
    {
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
            if world.pastePanelIsKept() {
                action = .pin; break
            }
            state = .pasteName(searching: searching)
            return [.pasteNameBegin(fresh: true), .pastePanelDismiss]
        case "r":
            guard world.pastePanelIsKept() else { return [] }
            state = .pasteName(searching: searching)
            return [.pasteNameBegin(fresh: false), .pastePanelDismiss]
        case "d": action = .delete
        case "x": action = .excludeApp
        case "f" where world.pastePanelIsFiles(),
             "o" where world.pastePanelOpens(),
             "m" where world.pastePanelMovesHere():
            state = .idle
            let verb: PanelAction = key == "f" ? .reveal : key == "o" ? .open : .moveHere
            return [.pastePanelAct(verb), .pastePanelDismiss, .exitPaste]
        case "s":
            state = .pasteSave(searching: searching)
            return [.pasteSaveBegin, .pastePanelDismiss]
        case "e":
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

    private mutating func pasteDoorPress(key: String, held: Bool, shift: Bool,
                                         world: EngineWorld) -> [EngineEffect]
    {
        guard held else { return [] }
        if key == "." {
            return shift ? [] : [.flash("✕ Keep has no microphone")]
        }
        state = .idle
        var effects: [EngineEffect] = [.pasteDoorClose(reason: "lode"), .exitPaste]
        if key != "escape" {
            effects.append(contentsOf: idlePress(key: key, shift: shift, world: world))
        }
        return effects
    }

    private mutating func pasteImagePress(key: String, held: Bool, shift: Bool,
                                          command: Bool, searching: Bool,
                                          world: EngineWorld) -> [EngineEffect]
    {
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
            state = .pasteSave(searching: searching)
            return [.pasteSaveBegin, .pasteImageClose(reason: "save")]
        case "h", "j", "k", "l":
            return [.pasteImageMove(key: key, fast: shift)]
        case "=":
            return [.pasteImageZoom(in: true)]
        case "-":
            return [.pasteImageZoom(in: false)]
        default:
            return []
        }
    }

    private mutating func pasteSavePress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool, searching: Bool,
                                         world: EngineWorld) -> [EngineEffect]
    {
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
            if command {
                return [.pasteSaveDelete(.all)]
            }
            if option {
                return [.pasteSaveDelete(.word)]
            }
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

    private mutating func pasteSourcePress(key: String, held: Bool, shift: Bool,
                                           command: Bool, option: Bool, searching: Bool,
                                           world: EngineWorld) -> [EngineEffect]
    {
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
            if command {
                return [.pasteSourceDelete(.all)]
            }
            if option {
                return [.pasteSourceDelete(.word)]
            }
            return [.pasteSourceDelete(.character)]
        default:
            guard !command, let typed = Keys.character(for: key, shift: shift) else { return [] }
            return [.pasteSourceType(typed)]
        }
    }

    private mutating func pasteNamePress(key: String, held: Bool, shift: Bool,
                                         command: Bool, option: Bool, searching: Bool,
                                         world: EngineWorld) -> [EngineEffect]
    {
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
            if command {
                return [.pasteNameDelete(.all)]
            }
            if option {
                return [.pasteNameDelete(.word)]
            }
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

    private mutating func bringPress(key: String, held: Bool, shift: Bool, command: Bool,
                                     option: Bool, control: Bool, listing: Bool,
                                     world: EngineWorld) -> [EngineEffect]
    {
        if held {
            if key == "/", shift {
                return [.toggleCheat]
            }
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
                if command {
                    return [.bringSourceDelete(.all)]
                }
                if option {
                    return [.bringSourceDelete(.word)]
                }
                return [.bringSourceDelete(.character)]
            default:
                guard !command, let typed = Keys.character(for: key, shift: shift) else { return [] }
                return [.bringSourceType(typed)]
            }
        }
        switch key {
        case "escape":
            if world.cheatVisible {
                return [.dismissCheat]
            }
            if world.enterPaste() {
                state = .paste(searching: false)
                return [.exitBring, .enterPaste]
            }
            state = .idle
            return [.exitBring]
        case "return":
            guard world.bringCardExists(Clipboard.recentLabels[0]) else {
                return [.flash("⌂ Nothing to bring yet")]
            }
            state = .idle
            return [.bringCommit(line: shift), .exitBring]
        case "tab" where !command:
            state = .bring(listing: true)
            return [.bringSourceShow]
        case "delete":
            if command {
                return [.bringDelete(.all)]
            }
            if option {
                return [.bringDelete(.word)]
            }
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

    static func isLetter(_ name: String) -> Bool {
        name.count == 1 && name.first!.isLetter
    }

    static func isDigit(_ name: String) -> Bool {
        name.count == 1 && name.first!.isNumber
    }

    static func isPlace(_ key: String) -> Bool {
        if Clipboard.recentLabels.contains(key) {
            return true
        }
        guard let slot = Int(key) else { return false }
        return slot >= 1 && slot <= Clipboard.pinSlots
    }

    static func display(_ letters: [String]) -> String {
        letters.joined(separator: " ")
    }

    static func keyed(_ display: String) -> String {
        "[lode]" + display.split(separator: " ").map { "[\($0)]" }.joined()
    }
}
