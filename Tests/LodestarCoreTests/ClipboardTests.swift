import XCTest
@testable import LodestarCore

final class ClipboardTests: XCTestCase {
    private func clip(_ id: String, minutesAgo: Int = 0, bytes: Int = 100,
                      preview: String = "", pinned: Int? = nil) -> Clipboard.Clip {
        Clipboard.Clip(id: id, kind: .text,
                       created: Date(timeIntervalSince1970: 1_000_000 - Double(minutesAgo) * 60),
                       sourceBundleID: "com.example", sourceAppName: "Example",
                       preview: preview.isEmpty ? id : preview, bytes: bytes, pinnedSlot: pinned)
    }

    private func refusal(types: [String] = [], app: String? = nil, text: String? = "hello",
                        bytes: Int = 10, apps: Set<String> = [], patterns: [String] = [],
                        maxItemBytes: Int = 20_000_000) -> Clipboard.Refusal? {
        Clipboard.refusal(types: types, sourceBundleID: app, text: text, bytes: bytes,
                          excludedApps: apps, excludedPatterns: patterns,
                          maxItemBytes: maxItemBytes)
    }

    // MARK: - What may be recorded

    /// The one test that must never regress: a password manager marks its
    /// clip concealed so tools like this look away. Recording it once is a
    /// breach that cannot be taken back.
    func testConcealedContentIsNeverRecorded() {
        for marker in Clipboard.refusedTypes {
            XCTAssertEqual(refusal(types: ["public.utf8-plain-text", marker]),
                           .concealed(marker), "\(marker) must be refused")
        }
    }

    func testConcealedIsJudgedBeforeAnythingElse() {
        // Even when every other rule would have admitted it.
        XCTAssertEqual(refusal(types: ["org.nspasteboard.ConcealedType"], text: "fine", bytes: 1),
                       .concealed("org.nspasteboard.ConcealedType"))
    }

    func testExcludedAppsAreRefusedCaseInsensitively() {
        XCTAssertEqual(refusal(app: "com.Example.Bank", apps: ["com.example.bank"]),
                       .excludedApp("com.example.bank"))
        XCTAssertNil(refusal(app: "com.example.notes", apps: ["com.example.bank"]))
    }

    func testExcludedPatternsMatchSubstringsCaseInsensitively() {
        XCTAssertEqual(refusal(text: "https://www.instagram.com/reel/abc123", patterns: ["instagram.com"]),
                       .excludedPattern("instagram.com"))
        XCTAssertEqual(refusal(text: "HTTPS://INSTAGRAM.COM/reel", patterns: ["instagram.com"]),
                       .excludedPattern("instagram.com"))
        XCTAssertNil(refusal(text: "https://example.com", patterns: ["instagram.com"]),
                     "an unrelated site from the same browser still records")
    }

    func testOversizeAndEmptyAreRefused() {
        XCTAssertEqual(refusal(bytes: 50_000_000, maxItemBytes: 20_000_000), .tooLarge(50_000_000))
        XCTAssertEqual(refusal(text: "   \n ", bytes: 0), .empty)
        XCTAssertNil(refusal(text: "   ", bytes: 4096), "whitespace with real bytes is an image or a native form")
    }

    func testPreviewCollapsesAndBounds() {
        XCTAssertEqual(Clipboard.preview(of: "  hello\r\nworld  "), "hello\nworld")
        XCTAssertEqual(Clipboard.preview(of: String(repeating: "x", count: 5000)).count, 2000)
    }

    /// A password manager's copy is refused before it is read, marked or
    /// not, whatever case its bundle id arrives in.
    func testAPasswordManagersCopyIsNeverRead() {
        XCTAssertEqual(Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                                      sourceBundleID: "com.1password.1password",
                                                      excludedApps: []),
                       .excludedApp("com.1password.1password"))
        XCTAssertNotNil(Clipboard.refusalBeforeReading(types: [], sourceBundleID: "com.apple.Passwords",
                                                       excludedApps: []))
        XCTAssertNil(Clipboard.refusalBeforeReading(types: [], sourceBundleID: "com.apple.Notes",
                                                    excludedApps: []))
    }

    /// A copy names its writer in `org.nspasteboard.source`: a password
    /// manager's menu-bar item copies while another app is in front, and the
    /// name it gives is judged like the app in front, the user's exclusions
    /// included. A plain copy that names an ordinary app is still kept.
    func testTheAppACopyNamesIsJudgedLikeTheAppInFront() {
        XCTAssertEqual(Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                                      sourceBundleID: "com.apple.Safari",
                                                      declaredSource: "com.Bitwarden.Desktop\n",
                                                      excludedApps: []),
                       .excludedApp("com.bitwarden.desktop"))
        XCTAssertEqual(Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                                      sourceBundleID: "com.apple.Notes",
                                                      declaredSource: "com.example.bank",
                                                      excludedApps: ["com.example.bank"]),
                       .excludedApp("com.example.bank"))
        XCTAssertNil(Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                                    sourceBundleID: "com.apple.Notes",
                                                    declaredSource: "com.apple.Safari",
                                                    excludedApps: []))
    }

    /// The managers the list was missing, each by the id its Mac build
    /// carries, and LastPass by its desktop app's id rather than only the
    /// older one.
    func testThePasswordManagersTheListNamesAreRefused() {
        for id in ["com.lastpass.lastpassmacdesktop", "com.nordsec.nordpass", "com.sibersystems.roboformmac",
                   "com.markmcguill.strongbox.mac", "com.outercorner.secrets", "com.hicknhacksoftware.macpass",
                   "com.apple.passwords.menubarextra", "com.keepersecurity.passwordmanager"] {
            XCTAssertEqual(Clipboard.refusalBeforeReading(types: [], sourceBundleID: id, excludedApps: []),
                           .excludedApp(id), id)
        }
        XCTAssertTrue(Clipboard.passwordApps.allSatisfy { $0 == $0.lowercased() },
                      "ids are matched lowercased, so the list is written lowercased")
    }

    // MARK: - Keepsakes are places, not a list

    /// Four places, filled from 4 down: the first thing kept sits under
    /// the index finger, and the little finger's place is the one most
    /// often free.
    func testANewKeepsakeTakesTheHighestFreePlace() {
        XCTAssertEqual(Clipboard.pinSlots, 4)
        XCTAssertEqual(Clipboard.nextFreeSlot(taken: []), 4)
        XCTAssertEqual(Clipboard.nextFreeSlot(taken: [4]), 3)
        XCTAssertEqual(Clipboard.nextFreeSlot(taken: [4, 2]), 3, "the hole is refilled first")
        XCTAssertEqual(Clipboard.nextFreeSlot(taken: [4, 3, 2]), 1)
        XCTAssertNil(Clipboard.nextFreeSlot(taken: Set(1...Clipboard.pinSlots)), "full")
    }

    /// The fifth place is gone: a keepsake there moves to the highest free
    /// place, once, and with nowhere to go stays in the history as a clip.
    func testAKeepsakeFromTheFifthPlaceIsSettled() {
        let settled = Clipboard.settlingSlots([clip("five", pinned: 5), clip("one", pinned: 1)])
        XCTAssertEqual(settled.map(\.pinnedSlot), [4, 1])
        let full = Clipboard.settlingSlots([clip("a", pinned: 1), clip("b", pinned: 2), clip("c", pinned: 3),
                                            clip("d", pinned: 4), clip("e", pinned: 5)])
        XCTAssertEqual(full.map(\.pinnedSlot), [1, 2, 3, 4, nil], "nowhere to go: a clip again, never lost")
        let twice = Clipboard.settlingSlots([clip("a", pinned: 2), clip("b", pinned: 2)])
        XCTAssertEqual(twice.map(\.pinnedSlot), [2, 4], "two claims on one place keep the first")
        var named = clip("n", pinned: 5)
        named.keptName = "Old name"
        let homeless = Clipboard.settlingSlots([clip("a", pinned: 1), clip("b", pinned: 2), clip("c", pinned: 3),
                                                clip("d", pinned: 4), named])
        XCTAssertNil(homeless.last?.keptName, "a clip again forgets the name it had as a keepsake")
        let calm = [clip("a", pinned: 3)]
        XCTAssertEqual(Clipboard.settlingSlots(calm), calm, "nothing to settle, nothing changes")
    }

    /// A keepsake is offered the name its first words give it, never cut
    /// inside a word; an image is named by what was read off it.
    func testAKeepsakeIsOfferedANameFromItsWords() {
        XCTAssertEqual(Clipboard.offeredName(for: clip("a", preview: "Prepare a change request for the change below")),
                       "Prepare a change request")
        XCTAssertEqual(Clipboard.offeredName(for: clip("b", preview: "git push origin local/keep")),
                       "git push origin")
        XCTAssertEqual(Clipboard.offeredName(for: clip("c", preview: "https://example.com/a/very/long/path/indeed")),
                       "https://example.com/a/ve", "one long word is cut at the limit")
        var shot = clip("d", preview: "image 1200×800")
        shot = Clipboard.Clip(id: "d", kind: .image, created: shot.created, sourceBundleID: nil, sourceAppName: nil,
                              preview: "image 1200×800", bytes: 1)
        XCTAssertEqual(Clipboard.offeredName(for: shot), "Image")
        let key = clip("k", preview: "export OPENAI_API_KEY=sk-proj-AbCdEf1234567890GhIjKlMnOpQr")
        XCTAssertFalse(Clipboard.offeredName(for: key).contains("AbCd"), "a name never holds a secret")
        XCTAssertFalse(Clipboard.offeredName(for: key).contains("sk-proj"))
        XCTAssertEqual(Clipboard.offeredName(for: clip("s", preview: "sk-proj-AbCdEf1234567890GhIjKlMnOpQr")), "Secret")
        var named = clip("e", preview: "anything at all", pinned: 4)
        named.keptName = "Review prompt"
        XCTAssertEqual(Clipboard.name(of: named), "Review prompt", "the hand's name wins")
    }

    /// A re-copy and an edit keep a keepsake's name with its place.
    func testAKeepsakeKeepsItsNameThroughACopyAndAnEdit() {
        var kept = clip("sig", preview: "old", pinned: 2)
        kept.keptName = "Signature"
        let merged = Clipboard.merging([kept], with: clip("sig", minutesAgo: -1))
        XCTAssertEqual(merged.first?.keptName, "Signature")
        let replaced = Clipboard.replacing([kept], id: "sig", with: clip("new", preview: "new"))
        XCTAssertEqual(replaced.first?.keptName, "Signature")
        XCTAssertEqual(replaced.first?.pinnedSlot, 2)
    }

    /// The property the whole pin design rests on: unpinning must not
    /// renumber the survivors, or a trained gesture silently changes meaning.
    func testUnpinningLeavesAHoleAndNeverRenumbers() {
        let clips = [clip("a", pinned: 1), clip("b", pinned: 2), clip("c", pinned: 3)]
        let afterUnpinningTwo = clips.filter { $0.id != "b" }
        XCTAssertEqual(Clipboard.pins(afterUnpinningTwo).map(\.pinnedSlot), [1, 3])
        XCTAssertEqual(Clipboard.nextFreeSlot(taken: [1, 3]), 4)
    }

    func testTheSourceListCountsTheRecentsOfEachApp() {
        func from(_ id: String, _ app: String?, pinned: Int? = nil) -> Clipboard.Clip {
            Clipboard.Clip(id: id, kind: .text, created: Date(), sourceBundleID: nil, sourceAppName: app,
                           preview: id, bytes: 1, pinnedSlot: pinned)
        }
        let counts = Clipboard.sourceCounts([from("a", "Safari"), from("b", "Safari"), from("c", "Notes"),
                                             from("d", "Safari", pinned: 1), from("e", nil)])
        XCTAssertEqual(counts, ["Safari": 2, "Notes": 1], "keepsakes and clips of no known source are not counted")
    }

    func testPinsSortBySlotAndLeaveTheRecentsAlone() {
        let clips = [clip("loose"), clip("c", pinned: 3), clip("a", pinned: 1)]
        XCTAssertEqual(Clipboard.pins(clips).map(\.id), ["a", "c"])
        XCTAssertEqual(Clipboard.recents(clips).map(\.id), ["loose"],
                       "a pinned clip never also occupies a recent card")
    }

    // MARK: - Copies reorder; pastes do not

    func testCopyingTheSameContentAgainMovesItToTheTop() {
        let existing = [clip("new", minutesAgo: 0), clip("old", minutesAgo: 10)]
        let merged = Clipboard.merging(existing, with: clip("old", minutesAgo: -1))
        XCTAssertEqual(merged.map(\.id), ["old", "new"])
        XCTAssertEqual(merged.count, 2, "a re-copy collapses, it does not duplicate")
    }

    func testRecopyingAPinnedClipKeepsItsSlot() {
        let existing = [clip("sig", pinned: 2)]
        let merged = Clipboard.merging(existing, with: clip("sig", minutesAgo: -1))
        XCTAssertEqual(merged.first?.pinnedSlot, 2, "a re-copy must not silently unpin")
    }

    /// The id is the content, so what was read off it is still true: a
    /// re-copied screenshot keeps the words it was found by, and the copy
    /// still brings its own moment and its own source.
    func testRecopyingAnImageKeepsItsCaption() {
        let shot = Clipboard.Clip(id: "shot", kind: .image, created: Date(timeIntervalSince1970: 100),
                                  sourceBundleID: "com.old", sourceAppName: "Old", preview: "image 8×8\nbuild failed",
                                  bytes: 10)
        let again = Clipboard.Clip(id: "shot", kind: .image, created: Date(timeIntervalSince1970: 900),
                                   sourceBundleID: "com.new", sourceAppName: "New", preview: "image 8×8",
                                   bytes: 10)
        let merged = Clipboard.merging([clip("other"), shot], with: again)
        XCTAssertEqual(merged.map(\.id), ["shot", "other"])
        XCTAssertEqual(merged.first?.preview, "image 8×8\nbuild failed", "the caption is not lost to the arrival")
        XCTAssertEqual(merged.first?.sourceAppName, "New", "the source is the copy's")
        XCTAssertEqual(merged.first?.created, Date(timeIntervalSince1970: 900), "and so is the moment")
    }

    func testRecopyingTextKeepsItsCountsAndLearnsThemIfItHadNone() {
        var counted = clip("t", preview: "text")
        counted.lines = 3
        counted.characters = 40
        var arrival = clip("t", minutesAgo: -1)
        arrival.lines = 3
        arrival.characters = 40
        XCTAssertEqual(Clipboard.merging([counted], with: arrival).first?.lines, 3)
        var old = clip("t", preview: "text")
        old.lines = nil
        old.characters = nil
        XCTAssertEqual(Clipboard.merging([old], with: arrival).first?.characters, 40,
                       "a card from before the counts takes them from the copy")
    }

    // MARK: - Retention

    func testTrimDropsOldestUntilUnderTheByteCeiling() {
        let clips = [clip("new", minutesAgo: 0, bytes: 400),
                     clip("mid", minutesAgo: 10, bytes: 400),
                     clip("old", minutesAgo: 20, bytes: 400)]
        XCTAssertEqual(Clipboard.trim(clips, maxBytes: 900, maxItems: 100), ["old"])
        XCTAssertEqual(Clipboard.trim(clips, maxBytes: 500, maxItems: 100), ["old", "mid"])
        XCTAssertEqual(Clipboard.trim(clips, maxBytes: 5000, maxItems: 100), [])
    }

    func testPinsAreNeverTrimmedButStillCountTowardTheCeiling() {
        let clips = [clip("pin", minutesAgo: 99, bytes: 800, pinned: 1),
                     clip("loose", minutesAgo: 0, bytes: 400)]
        let doomed = Clipboard.trim(clips, maxBytes: 900, maxItems: 100)
        XCTAssertEqual(doomed, ["loose"], "the loose clip absorbs the overage the pin caused")
        XCTAssertFalse(doomed.contains("pin"))
    }

    func testItemGuardrailTrimsEvenWhenBytesAreFine() {
        let clips = (0..<10).map { clip("c\($0)", minutesAgo: $0, bytes: 1) }
        let doomed = Clipboard.trim(clips, maxBytes: 1_000_000, maxItems: 4)
        XCTAssertEqual(doomed, ["c4", "c5", "c6", "c7", "c8", "c9"], "oldest first")
    }

    // MARK: - Search

    func testSearchMatchesPreviewSubstringsAndSkipsPins() {
        let clips = [clip("a", preview: "Hello World"), clip("b", preview: "goodbye"),
                     clip("p", preview: "Hello pinned", pinned: 1)]
        XCTAssertEqual(Clipboard.search(clips, query: "hello").map(\.id), ["a"])
        XCTAssertEqual(Clipboard.search(clips, query: "  ").map(\.id), ["a", "b"], "empty query is the plain list")
    }
}

/// The paste-mode grammar: a mode, not a hold — the cards on screen are what
/// make it unforgettable, and paging or searching needs both hands free.
final class PasteModeTests: XCTestCase {
    var core = EngineCore()
    var world = WorldStub()

    override func setUp() {
        core = EngineCore()
        world = WorldStub()
    }

    private func open() { _ = core.openPaste(world: world) }
    private func press(_ key: String, held: Bool = false, shift: Bool = false,
                       command: Bool = false, option: Bool = false, control: Bool = false) -> [EngineEffect] {
        core.keyDown(key: key, held: held, shift: shift, command: command,
                     option: option, control: control, world: world)
    }

    /// Open the strip and start typing at it — the state most of the
    /// search tests below begin from.
    private func openSearching() {
        open()
        _ = press("/")
    }

    func testTriggerOpensAndTogglesShut() {
        XCTAssertEqual(core.openPaste(world: world), [.hideBars, .enterPaste])
        XCTAssertEqual(core.state, .paste(searching: false))
        XCTAssertEqual(core.openPaste(world: world), [.exitPaste], "⇧⌘V again closes it")
        XCTAssertEqual(core.state, .idle)
    }

    func testTriggerTogglesShutFromACardsPanelToo() {
        open()
        _ = press("a", command: true)
        XCTAssertEqual(core.state, .pastePanel(searching: false))
        XCTAssertEqual(core.openPaste(world: world), [.exitPaste],
                       "the panel is still the strip, so ⇧⌘V still closes it")
        XCTAssertEqual(core.state, .idle)
    }

    func testNothingCopiedYetStaysIdle() {
        world.pasteAvailable = false
        XCTAssertEqual(core.openPaste(world: world), [.flash("⌂ nothing copied yet")])
        XCTAssertEqual(core.state, .idle)
    }

    /// A history that is still opening, or paused for its key, says so
    /// instead of "nothing copied yet", which would be untrue.
    func testAHistoryThatIsNotOpenSaysWhyInsteadOfNothingCopied() {
        world.pasteAvailable = false
        world.historyNotice = "⌂ clipboard history is opening — a moment"
        XCTAssertEqual(core.openPaste(world: world), [.flash("⌂ clipboard history is opening — a moment")])
        XCTAssertEqual(core.state, .idle)
    }

    /// The label names the card; the modifier names the verb.
    func testLabelPastesPlainAndShiftPastesAsCopied() {
        world.pasteCards.insert("f")
        open()
        XCTAssertEqual(press("a"), [.pasteRecent(label: "a", action: .plain), .exitPaste])
        XCTAssertEqual(core.state, .idle)
        open()
        XCTAssertEqual(press("f", shift: true), [.pasteRecent(label: "f", action: .native), .exitPaste])
    }

    /// ⏎ is yes to the lit card, the latest: J's paste, J's forms.
    func testReturnPastesTheLitCardInEveryForm() {
        world.pasteCards.insert("j")
        open()
        XCTAssertEqual(press("return"), [.pasteRecent(label: "j", action: .plain), .exitPaste])
        open()
        XCTAssertEqual(press("return", shift: true), [.pasteRecent(label: "j", action: .native), .exitPaste])
        open()
        XCTAssertEqual(press("return", command: true),
                       [.pasteRecent(label: "j", action: .panel), .pastePanelShow])
    }

    /// ⌃⏎ is J's reading, and is refused like ⌃J when J has none.
    func testControlReturnIsTheLitCardsReading() {
        world.pasteCards.insert("j")
        open()
        XCTAssertEqual(press("return", control: true), [.pasteRecent(label: "j", action: .reading), .exitPaste])
        world.readings = []
        open()
        XCTAssertEqual(press("return", control: true), [], "no reading, nothing pasted")
        XCTAssertEqual(core.state, .paste(searching: false))
    }

    /// While searching, ⏎ is still the best match's, never J's.
    func testReturnWhileSearchingStaysTheBestMatch() {
        world.pasteCards.insert("j")
        openSearching()
        XCTAssertEqual(press("return"), [.pasteSearchCommit(action: .plain), .exitPaste])
    }

    func testReturnWithNothingCopiedIsSwallowed() {
        open()
        XCTAssertEqual(press("return"), [], "no lit card, nothing to take")
        XCTAssertEqual(core.state, .paste(searching: false))
    }

    func testDigitsAddressPinsAndOnlyTheSlotsThatExist() {
        world.pasteCards.insert("2")
        open()
        XCTAssertEqual(press("2"), [.pastePinned(slot: 2, action: .plain), .exitPaste])
        open()
        XCTAssertEqual(press("9"), [], "there are only \(Clipboard.pinSlots) pins")
        XCTAssertEqual(core.state, .paste(searching: false), "and an unknown key does not close the strip")
    }

    /// The panel leaves the strip up — it is the rare half of a card's life.
    func testCommandOpensThePanelWithoutPasting() {
        open()
        XCTAssertEqual(press("a", command: true),
                       [.pasteRecent(label: "a", action: .panel), .pastePanelShow])
        XCTAssertEqual(core.state, .pastePanel(searching: false))
        XCTAssertEqual(press("d"), [.pastePanelAct(.delete), .pastePanelDismiss])
        XCTAssertEqual(core.state, .paste(searching: false), "back to the strip, not out")
    }

    /// A copy of files: F shows them, O opens one (never a group), M moves
    /// them where the Finder is, and each ends the strip, because the next
    /// thing happens in another app. On any other card the keys do nothing.
    func testAFileCardShowsOpensAndMovesItsFilesAndLeavesTheStrip() {
        open()
        _ = press("a", command: true)
        XCTAssertEqual(press("f"), [], "F means nothing on a card that is not files")
        world.panelIsFiles = true
        XCTAssertEqual(press("o"), [], "O opens one file, never a group")
        XCTAssertEqual(core.state, .pastePanel(searching: false))
        XCTAssertEqual(press("f"), [.pastePanelAct(.reveal), .pastePanelDismiss, .exitPaste])
        XCTAssertEqual(core.state, .idle)
        open()
        _ = press("a", command: true)
        world.panelOpens = true
        XCTAssertEqual(press("o"), [.pastePanelAct(.open), .pastePanelDismiss, .exitPaste])
        XCTAssertEqual(core.state, .idle)
        open()
        _ = press("a", command: true)
        world.panelMovesHere = false
        XCTAssertEqual(press("m"), [], "no move with the Finder not in front")
        world.panelMovesHere = true
        XCTAssertEqual(press("m"), [.pastePanelAct(.moveHere), .pastePanelDismiss, .exitPaste])
        XCTAssertEqual(core.state, .idle)
    }

    /// `E` on one file views it large in the image door, whose keys the
    /// grammar keeps; on a group it does what it did before, which is to
    /// try the draft (and be refused there, the card having no text of
    /// its own to edit).
    func testEOnOneFileOpensTheDoorAndOnAGroupItDoesNotView() {
        world.panelIsFiles = true
        world.panelOpens = true
        open()
        _ = press("a", command: true)
        XCTAssertEqual(press("e"), [.pasteImageShow, .pastePanelDismiss])
        XCTAssertEqual(core.state, .pasteImage(searching: false))
        XCTAssertEqual(press("escape"), [.pasteImageClose(reason: "escape")], "esc steps back to the strip")
        XCTAssertEqual(core.state, .paste(searching: false))
        _ = press("escape")

        world.panelOpens = false
        open()
        _ = press("a", command: true)
        XCTAssertEqual(press("e"), [.pastePanelAct(.edit), .pastePanelDismiss],
                       "a group is not viewed: the draft is asked, as before")
        XCTAssertEqual(core.state, .pasteDoor(searching: false))
    }

    // MARK: - The letter picks the card, the modifier picks the form

    /// `⌃` pastes the reading, in Keep and while searching alike, because
    /// it never types. `⌥` is the same as a bare letter in Keep.
    func testControlPastesTheReadingEverywhere() {
        open()
        XCTAssertEqual(press("a", control: true), [.pasteRecent(label: "a", action: .reading), .exitPaste])
        open()
        XCTAssertEqual(press("1", control: true), [.pastePinned(slot: 1, action: .reading), .exitPaste])
        open()
        XCTAssertEqual(press("a", option: true), [.pasteRecent(label: "a", action: .plain), .exitPaste],
                       "⌥ in Keep is the bare letter, so one chord works in every case")
        openSearching()
        XCTAssertEqual(press("s", control: true), [.pasteRecent(label: "s", action: .reading), .exitPaste])
        openSearching()
        XCTAssertEqual(press("x", control: true), [], "⌃ with no card behind it types nothing")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    /// `⏎` takes the best match in whichever form its modifier says.
    func testReturnTakesTheBestMatchInEachForm() {
        openSearching()
        XCTAssertEqual(press("return", shift: true), [.pasteSearchCommit(action: .native), .exitPaste])
        openSearching()
        XCTAssertEqual(press("return", control: true), [.pasteSearchCommit(action: .reading), .exitPaste])
    }

    /// `⇥` opens the list of sources, from Keep or a search; typing
    /// narrows it, `⏎` chooses and the search takes over, `esc` closes it.
    func testTabOpensTheSourceList() {
        open()
        XCTAssertEqual(press("tab"), [.pasteSourceShow])
        XCTAssertEqual(core.state, .pasteSource(searching: false))
        XCTAssertEqual(press("s"), [.pasteSourceType("s")])
        XCTAssertEqual(press("down"), [.pasteSourceMove(delta: 1)])
        XCTAssertEqual(press("delete"), [.pasteSourceDelete(.character)])
        XCTAssertEqual(press("escape"), [.pasteSourceClose])
        XCTAssertEqual(core.state, .paste(searching: false), "nothing changed")
        _ = press("tab")
        XCTAssertEqual(press("return"), [.pasteSourcePick])
        XCTAssertEqual(core.state, .paste(searching: true), "the search takes over, filtered")
        XCTAssertEqual(press("tab"), [.pasteSourceShow], "and from a search too")
        XCTAssertEqual(press("tab"), [.pasteSourceClose], "⇥ again closes the list")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    /// `K` keeps a clip and opens its name in place; on a keepsake it
    /// lets it go. `R` renames only a keepsake.
    func testKKeepsAndNamesInPlace() {
        open()
        _ = press("a", command: true)
        XCTAssertEqual(press("r"), [], "a clip that is not kept has no name to change")
        XCTAssertEqual(press("k"), [.pasteNameBegin(fresh: true), .pastePanelDismiss])
        XCTAssertEqual(core.state, .pasteName(searching: false))
        XCTAssertEqual(press("r"), [.pasteNameType("r")], "letters write the name")
        XCTAssertEqual(press("delete", option: true), [.pasteNameDelete(.word)])
        XCTAssertEqual(press("3", command: true), [.pasteNameMove(slot: 3)])
        XCTAssertEqual(press("5", command: true), [], "there are four places")
        XCTAssertEqual(press("return"), [.pasteNameCommit])
        XCTAssertEqual(core.state, .paste(searching: false))

        world.panelIsKept = true
        _ = press("1", command: true)
        XCTAssertEqual(press("k"), [.pastePanelAct(.pin), .pastePanelDismiss], "K lets a keepsake go")
        _ = press("1", command: true)
        XCTAssertEqual(press("r"), [.pasteNameBegin(fresh: false), .pastePanelDismiss])
        XCTAssertEqual(press("escape"), [.pasteNameCancel])
        XCTAssertEqual(core.state, .paste(searching: false))
    }

    /// `=` in an empty search turns Keep to Bring.
    func testEqualsTurnsAnEmptySearchToBring() {
        openSearching()
        XCTAssertEqual(press("="), [.exitPaste])
        XCTAssertEqual(core.state, .bring(listing: false))
        XCTAssertTrue(world.calls.contains("enterBring:false"))
        world.bringSucceeds = false
        core = EngineCore()
        openSearching()
        XCTAssertEqual(press("="), [], "no window to read: the search stays")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    /// Closing Keep while a name is written keeps the name as it stands.
    func testClosingKeepWhileNamingKeepsTheName() {
        open()
        _ = press("a", command: true)
        _ = press("k")
        XCTAssertEqual(core.openPaste(world: world), [.pasteNameCommit, .exitPaste])
        XCTAssertEqual(core.state, .idle)
    }

    func testEscapeStepsBackOneThingAtATime() {
        open()
        XCTAssertEqual(press("/"), [.pasteSearchBegin])
        XCTAssertEqual(press("escape"), [.pasteSearchEnd])
        XCTAssertEqual(core.state, .paste(searching: false), "search closes, mode stays")
        XCTAssertEqual(press("escape"), [.exitPaste])
        XCTAssertEqual(core.state, .idle)
    }

    func testSearchTypesAndCommits() {
        open()
        _ = press("/")
        XCTAssertEqual(press("h"), [.pasteSearchType("h")])
        XCTAssertEqual(press("delete"), [.pasteSearchDelete(.character)])
        XCTAssertEqual(press("right"), [.pasteSearchMove(delta: 1)])
        XCTAssertEqual(press("return"), [.pasteSearchCommit(action: .plain), .exitPaste])
        XCTAssertEqual(core.state, .idle)
    }

    /// Same bargain scroll and hints already make.
    func testALodeGestureExitsAndExecutes() {
        open()
        world.graph = ["s": .leaf]
        let effects = press("s", held: true)
        XCTAssertEqual(effects.first, .exitPaste)
        XCTAssertTrue(effects.contains(.summonGraph(letters: ["s"], beside: false, phrase: .opens(1))))
        XCTAssertEqual(core.state, .idle)
    }

    func testPlainTypingIsSwallowedSoNothingLeaks() {
        open()
        XCTAssertEqual(press("space"), [], "mode discipline")
        XCTAssertEqual(core.state, .paste(searching: false))
    }
}

extension PasteModeTests {
    /// The row's tenth key: `;` addresses a card exactly as a letter does,
    /// bare, shifted, with ⌘, and with ⌥ inside the search.
    func testSemicolonIsTheTenthLabel() {
        XCTAssertEqual(Clipboard.recentLabels, Array("jkl;fdsa").map(String.init),
                       "right hand first, out from the index finger, then the left")
        world.pasteCards.insert(";")
        var core = EngineCore()
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: ";", held: false, shift: false, command: false, world: world),
                       [.pasteRecent(label: ";", action: .plain), .exitPaste])
        core = EngineCore()
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: ";", held: false, shift: true, command: false, world: world),
                       [.pasteRecent(label: ";", action: .native), .exitPaste])
        core = EngineCore()
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: ";", held: false, shift: false, command: true, world: world),
                       [.pasteRecent(label: ";", action: .panel), .pastePanelShow])
        core = EngineCore()
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, command: false, world: world)
        XCTAssertEqual(core.keyDown(key: ";", held: false, shift: false, command: false,
                                    option: true, world: world),
                       [.pasteRecent(label: ";", action: .plain), .exitPaste], "⌥; addresses mid-search")
        core = EngineCore()
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, command: false, world: world)
        XCTAssertEqual(core.keyDown(key: ";", held: false, shift: false, command: false, world: world),
                       [.pasteSearchType(";")], "bare ; still types into the query")
    }

    /// ⌘C, ⌘X, ⌘Z belong to the app underneath — none of them address a
    /// card, so reaching for one ends the mode and the keystroke lands
    /// where it was aimed. ⌘V is the one exception: a paste into an input
    /// is what ⌘V means everywhere, and the strip's input is its band.
    func testCommandShortcutsOutsideTheAlphabetLeaveTheMode() {
        for key in ["c", "x", "z"] {
            var core = EngineCore()
            _ = core.openPaste(world: world)
            XCTAssertFalse(Clipboard.recentLabels.contains(key), "\(key) must not be a label")
            XCTAssertEqual(core.keyDown(key: key, held: false, shift: false,
                                        command: true, world: world),
                           [.exitPaste], "swallowed, not forwarded")
            XCTAssertTrue(core.isIdle, "and the strip is gone")
        }
        var core = EngineCore()
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: "v", held: false, shift: false, command: true, world: world),
                       [.pasteSearchBegin, .pasteSearchPaste],
                       "⌘V opens the band with the pasteboard's text")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    func testNonLabelLettersWithoutCommandAreStillSwallowed() {
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: "c", held: false, shift: false,
                                    command: false, world: world), [], "mode discipline")
    }

    func testDigitsBeyondThePinsLeaveTheModeWithCommand() {
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: "7", held: false, shift: false,
                                    command: true, world: world), [.exitPaste])
        XCTAssertTrue(core.isIdle)
    }

    func testDigitsBeyondThePinsAreStillSwallowedWithoutCommand() {
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.keyDown(key: "7", held: false, shift: false,
                                    command: false, world: world), [], "mode discipline")
        XCTAssertEqual(core.state, .paste(searching: false))
    }
}

extension PasteModeTests {
    /// ⌘ on a label with no card behind it opens no panel, which would
    /// draw nothing and swallow every label until escape, and does not
    /// close the strip either: it is a mis-hit over the cards.
    func testPanelWithNoCardBehindItStaysInsteadOfOpening() {
        _ = core.openPaste(world: world)
        XCTAssertFalse(world.pasteCardExists(address: "l"))
        XCTAssertEqual(core.keyDown(key: "l", held: false, shift: false,
                                    command: true, world: world), [])
        XCTAssertEqual(core.state, .paste(searching: false))
    }

    /// The panel still opens for a label that does have a card.
    func testPanelOpensForALiveLabel() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "a", held: false, shift: false, command: true, world: world)
        XCTAssertEqual(core.state, .pastePanel(searching: false))
        core.dismissPastePanel()
        XCTAssertEqual(core.state, .paste(searching: false), "back to a working strip")
    }

    func testDismissingThePanelIsHarmlessWhenNoPanelIsOpen() {
        _ = core.openPaste(world: world)
        core.dismissPastePanel()
        XCTAssertEqual(core.state, .paste(searching: false))
        core = EngineCore()
        core.dismissPastePanel()
        XCTAssertEqual(core.state, .idle)
    }
}

extension ClipboardTests {
    func testAgeReadsShortAndHonestly() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        func clipAged(_ seconds: TimeInterval) -> Clipboard.Clip {
            Clipboard.Clip(id: "x", kind: .text, created: base.addingTimeInterval(-seconds),
                           sourceBundleID: nil, sourceAppName: nil, preview: "", bytes: 0)
        }
        XCTAssertEqual(Clipboard.age(of: clipAged(5), now: base), "just now")
        XCTAssertEqual(Clipboard.age(of: clipAged(300), now: base), "5m ago")
        XCTAssertEqual(Clipboard.age(of: clipAged(7200), now: base), "2h ago")
        XCTAssertEqual(Clipboard.age(of: clipAged(3 * 86_400), now: base), "3d ago")
        XCTAssertEqual(Clipboard.age(of: clipAged(-10), now: base), "just now", "clock skew is not negative time")
    }
}

extension ClipboardTests {
    func testDroppingLastWordMatchesMacosBehaviour() {
        XCTAssertEqual(Clipboard.droppingLastWord("a big cat"), "a big ")
        XCTAssertEqual(Clipboard.droppingLastWord("a big cat  "), "a big ",
                       "trailing space goes with the word it follows")
        XCTAssertEqual(Clipboard.droppingLastWord("cat"), "")
        XCTAssertEqual(Clipboard.droppingLastWord(""), "")
        XCTAssertEqual(Clipboard.droppingLastWord("   "), "")
    }
}

extension PasteModeTests {
    func testSearchDeletionScopes() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, world: world)
        func delete(command: Bool = false, option: Bool = false) -> [EngineEffect] {
            core.keyDown(key: "delete", held: false, shift: false,
                         command: command, option: option, world: world)
        }
        XCTAssertEqual(delete(), [.pasteSearchDelete(.character)])
        XCTAssertEqual(delete(option: true), [.pasteSearchDelete(.word)])
        XCTAssertEqual(delete(command: true), [.pasteSearchDelete(.all)])
        XCTAssertEqual(core.state, .paste(searching: true), "deleting never leaves search")
    }
}

extension PasteModeTests {
    /// Opening a card's actions mid-search and closing them must put you
    /// back in the search you were in, not silently out of it.
    func testPanelOpenedFromSearchReturnsToSearch() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, world: world)
        _ = core.keyDown(key: "return", held: false, shift: false, command: true, world: world)
        XCTAssertEqual(core.state, .pastePanel(searching: true))
        _ = core.keyDown(key: "escape", held: false, shift: false, world: world)
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    func testPanelActionFromSearchAlsoReturnsToSearch() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, world: world)
        _ = core.keyDown(key: "return", held: false, shift: false, command: true, world: world)
        _ = core.keyDown(key: "d", held: false, shift: false, world: world)
        XCTAssertEqual(core.state, .paste(searching: true))
    }
}

extension PasteModeTests {
    /// Typing a query must not eat the app's own shortcuts — and reaching
    /// for one says the search is over.
    func testCommandLettersLeaveTheModeWhileSearching() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, world: world)
        XCTAssertEqual(core.keyDown(key: "c", held: false, shift: false,
                                    command: true, world: world), [.exitPaste])
        XCTAssertTrue(core.isIdle)
    }

    func testPlainLettersAreStillCharactersWhileSearching() {
        _ = core.openPaste(world: world)
        _ = core.keyDown(key: "/", held: false, shift: false, world: world)
        XCTAssertEqual(core.keyDown(key: "c", held: false, shift: false, world: world),
                       [.pasteSearchType("c")], "without ⌘ it is just a character")
    }
}

/// An image into a terminal: ⌘V cannot carry a picture down a pty, so the
/// clip rides as a file and the path is what lands.
final class PasteAsFilePathTests: XCTestCase {
    func testImageIntoTerminalGoesAsAPath() {
        XCTAssertTrue(Clipboard.pastesAsFilePath(
            kind: .image, frontmostBundleID: "com.mitchellh.ghostty"))
        XCTAssertTrue(Clipboard.pastesAsFilePath(
            kind: .image, frontmostBundleID: "com.apple.Terminal"))
    }

    func testTextIntoTerminalPastesNormally() {
        XCTAssertFalse(Clipboard.pastesAsFilePath(
            kind: .text, frontmostBundleID: "com.mitchellh.ghostty"))
    }

    func testImageIntoGraphicalAppKeepsThePicture() {
        XCTAssertFalse(Clipboard.pastesAsFilePath(
            kind: .image, frontmostBundleID: "com.apple.Notes"))
        XCTAssertFalse(Clipboard.pastesAsFilePath(
            kind: .image, frontmostBundleID: nil))
    }

    /// The reader checks the extension before it opens the file, so the name
    /// has to be one it recognises.
    func testPasteExtensionIsRecognisedByReaders() {
        XCTAssertTrue(["png", "jpg", "jpeg", "gif", "webp"]
            .contains(Clipboard.pasteableImageExtension))
    }

    func testBundleIDsAreStoredLowercasedSoTheLookupCanFold() {
        for id in Clipboard.terminalBundleIDs {
            XCTAssertEqual(id, id.lowercased(),
                           "\(id) would never match a folded lookup")
        }
    }
}

/// Leaving clipboard mode for reasons that are not a paste: a click landing
/// somewhere else, or ⌘ reaching for a shortcut the strip has no claim on.
final class PasteModeExitTests: XCTestCase {
    private func opened(_ world: WorldStub) -> EngineCore {
        var core = EngineCore()
        _ = core.openPaste(world: world)
        return core
    }

    func testClickLeavesTheMode() {
        var core = opened(WorldStub())
        let effects = core.leavePaste()
        XCTAssertTrue(core.isIdle)
        XCTAssertTrue(effects.contains(.exitPaste))
        XCTAssertTrue(effects.contains(.pastePanelDismiss))
    }

    func testClickWithNoStripOpenDoesNothing() {
        var core = EngineCore()
        XCTAssertTrue(core.leavePaste().isEmpty)
        XCTAssertTrue(core.isIdle)
    }

    func testCommandWithNoCardBehindItLeavesAndSwallowsTheKey() {
        let world = WorldStub()
        var core = opened(world)
        // "w" addresses nothing on the strip: ⌘W belongs to the app.
        let effects = core.keyDown(key: "w", held: false, shift: false,
                                   command: true, option: false, world: world)
        XCTAssertTrue(core.isIdle)
        XCTAssertEqual(effects, [.exitPaste], "⌘W must not reach the window")
    }

    func testCommandOnAnEmptyPinSlotStaysAndSwallowsTheKey() {
        let world = WorldStub()
        var core = opened(world)
        // Pin one is filled in the stub; pin four is not, and is drawn as a
        // place that says "Keep here", so ⌘4 over it is a mis-hit.
        let effects = core.keyDown(key: "4", held: false, shift: false,
                                   command: true, option: false, world: world)
        XCTAssertEqual(core.state, .paste(searching: false))
        XCTAssertEqual(effects, [])
    }

    func testCommandOnADigitBeyondThePinsStillLeaves() {
        let world = WorldStub()
        var core = opened(world)
        // There is no place 5, so ⌘5 is the app's tab switch.
        let effects = core.keyDown(key: "5", held: false, shift: false,
                                   command: true, option: false, world: world)
        XCTAssertTrue(core.isIdle)
        XCTAssertEqual(effects, [.exitPaste])
    }

    /// A bare key on a place with no card behind it is a mis-hit and the
    /// strip stays: closing on it was Keep's commonest way to end with
    /// nothing pasted. The digit of a free keepsake place, and a label when
    /// fewer than eight clips exist, are the two cases.
    func testABareKeyOnAFreePlaceStaysInKeep() {
        let world = WorldStub()
        var core = opened(world)
        XCTAssertEqual(core.keyDown(key: "3", held: false, shift: false,
                                    command: false, option: false, world: world), [])
        XCTAssertEqual(core.state, .paste(searching: false), "a free keepsake place")
        XCTAssertEqual(core.keyDown(key: "l", held: false, shift: false,
                                    command: false, option: false, world: world), [])
        XCTAssertEqual(core.state, .paste(searching: false), "a label with no clip behind it")
        XCTAssertEqual(core.keyDown(key: "l", held: false, shift: true,
                                    command: false, option: false, world: world), [])
        XCTAssertEqual(core.keyDown(key: "3", held: false, shift: false, command: false,
                                    option: false, control: true, world: world), [])
        XCTAssertEqual(core.state, .paste(searching: false), "in every form")
        XCTAssertEqual(core.keyDown(key: "s", held: false, shift: false,
                                    command: false, option: false, world: world),
                       [.pasteRecent(label: "s", action: .plain), .exitPaste],
                       "and a place with a card still pastes")
    }

    /// ⏎ over a query nothing answers has no best match to take; the strip
    /// stays in the search with the words still typed.
    func testReturnWithNoMatchKeepsTheSearchAndItsQuery() {
        let world = WorldStub()
        world.bestMatch = false
        var core = opened(world)
        _ = core.keyDown(key: "/", held: false, shift: false,
                         command: false, option: false, world: world)
        _ = core.keyDown(key: "q", held: false, shift: false,
                         command: false, option: false, world: world)
        for (shift, command, control) in [(false, false, false), (true, false, false),
                                          (false, true, false), (false, false, true)] {
            XCTAssertEqual(core.keyDown(key: "return", held: false, shift: shift, command: command,
                                        option: false, control: control, world: world), [])
            XCTAssertEqual(core.state, .paste(searching: true))
        }
        world.bestMatch = true
        XCTAssertEqual(core.keyDown(key: "return", held: false, shift: false,
                                    command: false, option: false, world: world),
                       [.pasteSearchCommit(action: .plain), .exitPaste])
    }

    func testCommandOnALiveCardStillOpensItsActions() {
        let world = WorldStub()
        var core = opened(world)
        let effects = core.keyDown(key: "s", held: false, shift: false,
                                   command: true, option: false, world: world)
        XCTAssertFalse(core.isIdle)
        XCTAssertEqual(effects, [.pasteRecent(label: "s", action: .panel), .pastePanelShow])
    }

    func testCommandWhileSearchingLeavesTheMode() {
        let world = WorldStub()
        var core = opened(world)
        _ = core.keyDown(key: "/", held: false, shift: false,
                         command: false, option: false, world: world)
        let effects = core.keyDown(key: "c", held: false, shift: false,
                                   command: true, option: false, world: world)
        XCTAssertTrue(core.isIdle)
        XCTAssertEqual(effects, [.exitPaste])
    }

    /// The editing shortcuts belong to the search field, not to the app.
    func testCommandDeleteAndReturnStillServeTheSearch() {
        let world = WorldStub()
        var core = opened(world)
        _ = core.keyDown(key: "/", held: false, shift: false,
                         command: false, option: false, world: world)
        XCTAssertEqual(core.keyDown(key: "delete", held: false, shift: false,
                                    command: true, option: false, world: world),
                       [.pasteSearchDelete(.all)])
        XCTAssertFalse(core.isIdle)
    }
}

/// The verdict reachable from the type list alone. The caller uses this to
/// refuse a concealed clip without reading a byte of it.
final class RefusalBeforeReadingTests: XCTestCase {
    func testConcealedIsRefusedFromTypesAlone() {
        XCTAssertEqual(
            Clipboard.refusalBeforeReading(types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"],
                                           sourceBundleID: "com.1password.1password",
                                           excludedApps: []),
            .concealed("org.nspasteboard.ConcealedType"))
    }

    func testExcludedAppIsRefusedFromItsBundleAlone() {
        XCTAssertEqual(
            Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                           sourceBundleID: "com.Example.App",
                                           excludedApps: ["com.example.app"]),
            .excludedApp("com.example.app"))
    }

    func testOrdinaryClipSurvivesTheEarlyGate() {
        XCTAssertNil(
            Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                           sourceBundleID: "com.apple.Notes",
                                           excludedApps: []))
    }

    /// The full check must agree with the early one, or a clip could pass
    /// the gate and be refused later — after it had been read.
    func testFullRefusalAgreesWithTheEarlyGate() {
        let types = ["org.nspasteboard.ConcealedType"]
        XCTAssertEqual(
            Clipboard.refusalBeforeReading(types: types, sourceBundleID: nil, excludedApps: []),
            Clipboard.refusal(types: types, sourceBundleID: nil, text: "secret", bytes: 6,
                              excludedApps: [], excludedPatterns: [], maxItemBytes: 100))
    }
}

/// Lodestar's own handover files must not come back as clips.
final class HandoverPathTests: XCTestCase {
    private let temp = "/var/folders/ab/xyz/T"

    func testOurOwnPasteFileIsRecognised() {
        XCTAssertTrue(Clipboard.isOwnHandoverPath(
            "\(temp)/lodestar-deadbeef.png", temporaryDirectory: temp))
    }

    func testTrailingWhitespaceDoesNotHideIt() {
        XCTAssertTrue(Clipboard.isOwnHandoverPath(
            "\(temp)/lodestar-deadbeef.png\n", temporaryDirectory: temp))
    }

    func testSomeoneElsesTempFileIsAnOrdinaryClip() {
        XCTAssertFalse(Clipboard.isOwnHandoverPath(
            "\(temp)/screenshot.png", temporaryDirectory: temp))
    }

    func testAPathOutsideTempIsAnOrdinaryClip() {
        XCTAssertFalse(Clipboard.isOwnHandoverPath(
            "/Users/vac/lodestar-notes.png", temporaryDirectory: temp))
        XCTAssertFalse(Clipboard.isOwnHandoverPath(nil, temporaryDirectory: temp))
    }
}

/// Searching the history: a literal hit is what you meant, the letters in
/// order are how you find what you half remember.
final class ClipboardSearchTests: XCTestCase {
    private func clip(_ id: String, _ text: String, minutesAgo: Double) -> Clipboard.Clip {
        Clipboard.Clip(id: id, kind: .text,
                       created: Date().addingTimeInterval(-60 * minutesAgo),
                       sourceBundleID: nil, sourceAppName: nil,
                       preview: text, bytes: text.utf8.count)
    }

    func testLettersInOrderFindWhatSubstringCannot() {
        let clips = [clip("a", "git commit -m \"the menu\"", minutesAgo: 1)]
        XCTAssertEqual(Clipboard.search(clips, query: "gitcom").map(\.id), ["a"],
                       "gitcom must reach git commit")
        XCTAssertNil(Clipboard.relevance(of: "git commit", to: "zzz"))
    }

    func testALiteralHitOutranksLettersInOrder() {
        let literal = clip("literal", "the release notes", minutesAgo: 90)
        let scattered = clip("scattered", "table of extra elements", minutesAgo: 1)
        // "tle" appears in order in the scattered one, literally in neither;
        // "rel" is literal in the first only.
        let ranked = Clipboard.search([scattered, literal], query: "rel")
        XCTAssertEqual(ranked.first?.id, "literal",
                       "a literal hit beats a newer subsequence match")
    }

    func testAnEarlierHitOutranksALaterOne() {
        let early = clip("early", "lodestar ships tonight", minutesAgo: 200)
        let late = clip("late", "a very long preamble before the word lodestar", minutesAgo: 1)
        XCTAssertEqual(Clipboard.search([late, early], query: "lodestar").map(\.id),
                       ["early", "late"])
    }

    func testOneLetterDoesNotMatchBySubsequence() {
        // Every clip contains an "e" somewhere; that is noise, not a search.
        let clips = [clip("a", "the quick brown fox", minutesAgo: 1),
                     clip("b", "xyz", minutesAgo: 2)]
        XCTAssertEqual(Clipboard.search(clips, query: "e").map(\.id), ["a"],
                       "one letter is substring only")
    }

    func testTiesKeepNewestFirst() {
        let older = clip("older", "same", minutesAgo: 50)
        let newer = clip("newer", "same", minutesAgo: 1)
        XCTAssertEqual(Clipboard.search([newer, older], query: "same").map(\.id),
                       ["newer", "older"])
    }

    func testLengthIsNotHeldAgainstAClip() {
        let long = clip("long", String(repeating: "context ", count: 200) + "needle", minutesAgo: 1)
        let short = clip("short", "nettle", minutesAgo: 2)
        XCTAssertEqual(Clipboard.search([short, long], query: "needle").first?.id, "long",
                       "the clip that actually contains it wins, however long it is")
    }

    /// A single-pointer byte scan cannot do this: the failed third byte has
    /// already eaten the second "a" that the match needed.
    /// A caller with the recents in hand skips filtering the history for
    /// them, and must get the answer the whole history would give.
    func testSearchingTheRecentsAnswersAsSearchingTheHistoryDoes() {
        var pinned = clip("p", "deploy notes pinned", minutesAgo: 0)
        pinned.pinnedSlot = 2
        let clips = [clip("a", "deploy to staging", minutesAgo: 1), pinned,
                     clip("b", "the dep loy plan", minutesAgo: 2), clip("c", "unrelated", minutesAgo: 3),
                     clip("d", "Deployment checklist", minutesAgo: 4)]
        for query in ["", "  ", "deploy", "dpl", "x", "DEP", "d"] {
            let whole = ClipboardSearchIndex().search(clips, query: query).map(\.id)
            XCTAssertEqual(ClipboardSearchIndex().search(recents: Clipboard.recents(clips), query: query).map(\.id),
                           whole, "query \"\(query)\"")
            XCTAssertFalse(whole.contains("p"), "a keepsake is never a card")
        }
    }

    func testASubstringThatRepeatsIsStillFound() {
        let clips = [clip("a", "aaab", minutesAgo: 1)]
        XCTAssertEqual(Clipboard.search(clips, query: "aab").map(\.id), ["a"])
        XCTAssertNotNil(Clipboard.relevance(of: "xxabcabd", to: "abcabd"))
    }

    func testMatchingIsCaseInsensitiveBothWays() {
        XCTAssertNotNil(Clipboard.relevance(of: "The Release Notes", to: "release"))
        XCTAssertNotNil(Clipboard.relevance(of: "SHOUTING CLIP", to: "shout"))
    }

    func testEmptyQueryIsTheOrdinaryStrip() {
        let clips = [clip("a", "one", minutesAgo: 1), clip("b", "two", minutesAgo: 2)]
        XCTAssertEqual(Clipboard.search(clips, query: "   ").map(\.id), ["a", "b"])
    }

    /// The strip keeps one index: the first search folds every clip once,
    /// and each keystroke after it finds its clip among the others.
    func testAKeystrokeOverAFullHistoryFindsTheClipItNames() {
        let filler = String(repeating: "the quick brown fox jumps over it. ", count: 5)
        let clips = (0..<500).map { clip("c\($0)", filler + "marker\($0)", minutesAgo: Double($0)) }
        let index = ClipboardSearchIndex()
        XCTAssertFalse(Clipboard.search(clips, query: "m", index: index).isEmpty, "the first search folds them all")
        XCTAssertEqual(Clipboard.search(clips, query: "marker499", index: index).first?.id, "c499")
    }

    /// This runs on every keystroke while the strip is open, against a
    /// history capped at ten thousand clips. A regression here is felt as
    /// typing lag, so it is measured rather than assumed. What is measured
    /// is how long a machine takes, which only a machine of one's own can
    /// say: it runs at the desk, and the test above holds what it finds.
    func testSearchingAFullHistoryStaysInteractive() throws {
        try TimingLane.require()
        let filler = String(repeating: "the quick brown fox jumps over it. ", count: 55)
        let clips = (0..<10_000).map { clip("c\($0)", filler + "marker\($0)", minutesAgo: Double($0)) }
        // The strip keeps one index: the first search folds every clip once,
        // and each keystroke after it compares bytes.
        let index = ClipboardSearchIndex()
        // Thread CPU time, not the wall: a busy machine slowed the fold to
        // four seconds on a desk without the code changing at all.
        let (_, folding) = ThreadClock.measure { Clipboard.search(clips, query: "m", index: index) }
        let (hits, elapsed) = ThreadClock.measure { Clipboard.search(clips, query: "marker9999", index: index) }
        XCTAssertEqual(hits.first?.id, "c9999")
        // The shipped app is optimized; a debug run carries bounds checks and
        // no inlining and lands roughly ten times slower, so the number that
        // matters is the release one.
        // The debug fold measures about 2.4 s of CPU on an M1 Max; the bound
        // is there to catch a change of order, which costs a hundredfold.
        #if DEBUG
        let (ceiling, foldCeiling) = (1.0, 6.0)
        #else
        let (ceiling, foldCeiling) = (0.05, 0.3)
        #endif
        XCTAssertLessThan(elapsed, ceiling, "a keystroke over 10k long clips took \(elapsed)s")
        XCTAssertLessThan(folding, foldCeiling, "folding 10k long clips took \(folding)s")
        print("keystroke over 10k × \(filler.count) chars: \(String(format: "%.3f", elapsed))s, "
              + "first fold \(String(format: "%.3f", folding))s")
    }
}

extension PasteModeTests {
    /// What people search a clipboard for is file names, identifiers and
    /// commands. A band that took letters and digits alone could not be
    /// typed most of them.
    func testEveryCharacterKeyExtendsTheQuery() {
        openSearching()
        XCTAssertEqual(press("-"), [.pasteSearchType("-")])
        XCTAssertEqual(press("-", shift: true), [.pasteSearchType("_")])
        XCTAssertEqual(press("."), [.pasteSearchType(".")])
        XCTAssertEqual(press("2", shift: true), [.pasteSearchType("@")])
        XCTAssertEqual(press("a", shift: true), [.pasteSearchType("A")])
        XCTAssertEqual(press("space"), [.pasteSearchType(" ")])
        XCTAssertEqual(press("/"), [.pasteSearchType("/")],
                       "the key that opened the search is a character inside it")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    /// ⌘ still means the app's shortcut rather than a character, whatever
    /// key it is held with.
    func testCommandPunctuationWhileSearchingLeavesTheMode() {
        openSearching()
        XCTAssertEqual(press("[", command: true), [.exitPaste], "⌘[ belongs to the app")
        XCTAssertTrue(core.isIdle)
    }

    /// The chips stay on the cards while you type, and ⌥ is what makes
    /// them true — every match one keystroke away, not an arrow walk.
    func testOptionAddressesACardWhileSearching() {
        openSearching()
        XCTAssertEqual(press("a", option: true),
                       [.pasteRecent(label: "a", action: .plain), .exitPaste])
        XCTAssertTrue(core.isIdle)
    }

    /// The same addressing, so the same verbs ride on it.
    func testOptionCarriesTheStripsOwnVerbs() {
        openSearching()
        XCTAssertEqual(press("s", shift: true, option: true),
                       [.pasteRecent(label: "s", action: .native), .exitPaste])
        openSearching()
        XCTAssertEqual(press("d", command: true, option: true),
                       [.pasteRecent(label: "d", action: .panel), .pastePanelShow])
        XCTAssertEqual(core.state, .pastePanel(searching: true),
                       "and escape from there comes back to the search")
    }

    func testOptionAddressesPinsWhileSearchingToo() {
        openSearching()
        XCTAssertEqual(press("1", option: true),
                       [.pastePinned(slot: 1, action: .plain), .exitPaste])
    }

    /// A mis-hit must not throw away the query, which is the one thing
    /// this mode holds that pressing the key again cannot bring back.
    func testAnAddressWithNothingBehindItKeepsTheSearch() {
        openSearching()
        _ = press("h")
        XCTAssertEqual(press("l", option: true), [], "no card answers to l")
        XCTAssertEqual(press("4", option: true), [], "pin four is empty")
        XCTAssertEqual(core.state, .paste(searching: true))
    }

    /// Nothing changes on the strip itself: there, a letter is already an
    /// address and ⌥ is not what makes it one.
    func testOptionOnTheStripItselfIsStillJustTheLabel() {
        open()
        XCTAssertEqual(press("a", option: true),
                       [.pasteRecent(label: "a", action: .plain), .exitPaste])
    }
}

extension ClipboardTests {
    // MARK: - A copy is its items

    /// The test that must not regress: the index on disk was written
    /// before a copy could be several things, and a clip that will not
    /// decode takes the whole history down with it.
    func testAClipWrittenBeforeMultiItemCaptureStillDecodes() throws {
        let legacy = #"{"bytes":12,"created":760000,"id":"abc","kind":"text","#
            + #""nativeTypes":["public.html"],"preview":"hello"}"#
        let clip = try JSONDecoder().decode(Clipboard.Clip.self, from: Data(legacy.utf8))
        XCTAssertEqual(clip.itemCount, 1)
        XCTAssertEqual(clip.itemTypes, [["public.html"]])
        XCTAssertTrue(clip.hasNativeForm)
        XCTAssertNil(clip.itemsLabel, "one item says nothing")
    }

    /// And the ordinary copy keeps writing what it always wrote: the index
    /// is rewritten for the life of the app, and a key that says nothing
    /// is not worth ten thousand writes.
    func testASingleItemCopyWritesNoKeyItDoesNotNeed() throws {
        let clip = Clipboard.Clip(id: "a", kind: .text, created: Date(),
                                  sourceBundleID: nil, sourceAppName: nil,
                                  preview: "x", bytes: 1, nativeTypes: ["public.html"])
        let json = String(decoding: try JSONEncoder().encode(clip), as: UTF8.self)
        XCTAssertFalse(json.contains("otherItemTypes"))
    }

    func testEveryItemsTypesSurviveTheRoundTrip() throws {
        let clip = Clipboard.Clip(id: "a", kind: .text, created: Date(),
                                  sourceBundleID: nil, sourceAppName: nil,
                                  preview: "x", bytes: 3,
                                  nativeTypes: [Clipboard.fileURLType],
                                  otherItemTypes: [[Clipboard.fileURLType],
                                                   [Clipboard.fileURLType]])
        let decoded = try JSONDecoder().decode(
            Clipboard.Clip.self, from: try JSONEncoder().encode(clip))
        XCTAssertEqual(decoded.itemCount, 3)
        XCTAssertEqual(decoded.itemTypes.count, 3)
        XCTAssertEqual(decoded.itemsLabel, "3 files")
    }

    func testTheCardNamesFilesWhenItHonestlyCan() {
        XCTAssertNil(Clipboard.itemsLabel(itemTypes: [[Clipboard.fileURLType]]))
        XCTAssertEqual(Clipboard.itemsLabel(
            itemTypes: [[Clipboard.fileURLType], [Clipboard.fileURLType]]), "2 files")
        XCTAssertEqual(Clipboard.itemsLabel(
            itemTypes: [[Clipboard.fileURLType], ["public.html"]]), "2 items",
                       "one of them is not a file, so the card does not claim they are")
    }

    /// A re-copy has to land on the card it already has, so the one-item
    /// name is the one every clip on disk was written with.
    func testIdentityIsUnchangedForOneItemAndUnambiguousForSeveral() {
        let ab = Data("ab".utf8)
        let c = Data("c".utf8)
        XCTAssertEqual(Clipboard.identityData(items: [ab]), ab)
        XCTAssertEqual(Clipboard.identityData(items: []), Data())
        XCTAssertNotEqual(Clipboard.identityData(items: [ab, c]),
                          Clipboard.identityData(items: [Data("abc".utf8)]),
                          "two files copied together are not their contents run together")
        XCTAssertNotEqual(Clipboard.identityData(items: [ab, c]),
                          Clipboard.identityData(items: [c, ab]),
                          "order is part of what was copied")
    }

    /// Kept in part is worse than not kept: a card that pastes some of
    /// what you copied looks like it worked.
    func testACopyTooLongToHoldIsRefusedWhole() {
        func verdict(_ count: Int) -> Clipboard.Refusal? {
            Clipboard.refusalBeforeReading(types: ["public.utf8-plain-text"],
                                           sourceBundleID: nil, excludedApps: [],
                                           itemCount: count)
        }
        XCTAssertNil(verdict(Clipboard.maxItemsPerClip))
        XCTAssertEqual(verdict(Clipboard.maxItemsPerClip + 1),
                       .tooManyItems(Clipboard.maxItemsPerClip + 1))
    }

    /// And a concealed item still outranks it — the count is never a
    /// reason to have read one.
    func testConcealedOutranksTheItemCeiling() {
        XCTAssertEqual(
            Clipboard.refusalBeforeReading(types: ["org.nspasteboard.ConcealedType"],
                                           sourceBundleID: nil, excludedApps: [],
                                           itemCount: 9_000),
            .concealed("org.nspasteboard.ConcealedType"))
    }

    // MARK: - A card is found by what it shows and where it came from

    func testAnImageIsFoundByWhatItShows() {
        var image = clip("shot", preview: Clipboard.imagePreview(width: 1200, height: 800))
        image.preview = Clipboard.captioned(image.preview,
                                            with: "Fatal error: index out of range\nat main.swift:42")
        let text = clip("note", preview: "groceries")
        XCTAssertEqual(Clipboard.search([text, image], query: "fatal").map(\.id), ["shot"])
        XCTAssertTrue(image.preview.hasPrefix("image 1200×800\n"), "the size line stays first")
    }

    func testImagePreviewWithoutTextIsTheSizeAlone() {
        XCTAssertEqual(Clipboard.imagePreview(width: 10, height: 20), "image 10×20")
        XCTAssertEqual(Clipboard.imagePreview(width: 10, height: 20, text: "  \n"), "image 10×20")
        XCTAssertEqual(Clipboard.imagePreview(width: 10, height: 20, text: "hello"), "image 10×20\nhello")
    }

    func testCaptionedReplacesAnOlderCaptionRatherThanStacking() {
        let once = Clipboard.captioned("image 1×1", with: "first")
        let twice = Clipboard.captioned(once, with: "second")
        XCTAssertEqual(twice, "image 1×1\nsecond")
        XCTAssertEqual(Clipboard.captioned("image 1×1", with: "  "), "image 1×1",
                       "nothing read, nothing added")
    }

    func testSourceHostIsTheBareHost() {
        XCTAssertEqual(Clipboard.sourceHost(fromURL: "https://www.github.com/x/y?z=1"), "github.com")
        XCTAssertEqual(Clipboard.sourceHost(fromURL: "  https://Docs.Example.org/a  "), "docs.example.org")
        XCTAssertNil(Clipboard.sourceHost(fromURL: "not a url"))
        XCTAssertNil(Clipboard.sourceHost(fromURL: nil))
        XCTAssertNil(Clipboard.sourceHost(fromURL: ""))
        XCTAssertNil(Clipboard.sourceHost(fromURL: "https://www./"))
    }

    func testTheHostIsASecondAddress() {
        var fromGitHub = clip("code", preview: "func foo() {}")
        fromGitHub.sourceHost = "github.com"
        let says = clip("says", preview: "github is down")
        let other = clip("other", preview: "lunch")
        XCTAssertEqual(Clipboard.search([other, fromGitHub, says], query: "github").map(\.id),
                       ["says", "code"],
                       "a literal hit in the text outranks the page; the page still answers")
        XCTAssertEqual(Clipboard.search([other, fromGitHub], query: "hub").map(\.id), ["code"])
    }

    /// A color is found by what it is called, as a page is by its host.
    func testAColorIsFoundByItsName() {
        let hex = clip("hex", preview: "#FF4F00")
        let says = clip("says", preview: "orange juice")
        let other = clip("other", preview: "lunch")
        XCTAssertEqual(Clipboard.search([other, hex, says], query: "orange").map(\.id), ["says", "hex"],
                       "a literal hit outranks the name; the name still answers")
        XCTAssertEqual(Clipboard.search([other, hex], query: "international").map(\.id), ["hex"])
        XCTAssertEqual(Clipboard.search([other, hex], query: "Orange").map(\.id), ["hex"], "any case")
    }

    /// The kept index answers exactly as a fresh one, and a clip edited in
    /// the door is searched by its new text.
    func testTheKeptIndexFollowsAnEditedClip() {
        let index = ClipboardSearchIndex()
        var edited = clip("a", preview: "first draft")
        XCTAssertEqual(Clipboard.search([edited], query: "draft", index: index).map(\.id), ["a"])
        edited.preview = "final copy"
        XCTAssertEqual(Clipboard.search([edited], query: "draft", index: index).map(\.id), [])
        XCTAssertEqual(Clipboard.search([edited], query: "copy", index: index).map(\.id), ["a"])
    }

    /// Outside ASCII the search keeps Unicode's folding, which bytes cannot do.
    func testANonASCIIQueryStillFolds() {
        let clips = [clip("a", preview: "Über alles"), clip("b", preview: "naïve plan")]
        XCTAssertEqual(Clipboard.search(clips, query: "über").map(\.id), ["a"])
        XCTAssertEqual(Clipboard.search(clips, query: "NAÏVE").map(\.id), ["b"])
    }

    func testARestoreIsRecognizedByItsMarker() {
        XCTAssertTrue(Clipboard.isRestore(types: ["public.utf8-plain-text", "com.raycast.RestoredType"]))
        XCTAssertFalse(Clipboard.isRestore(types: ["public.utf8-plain-text"]))
        XCTAssertFalse(Clipboard.isRestore(types: []))
    }

    func testAPastedQueryIsOneLineAndBounded() {
        XCTAssertEqual(Clipboard.pastedQuery("  hello\n\n  world\t!  "), "hello world !")
        XCTAssertEqual(Clipboard.pastedQuery(""), "")
        XCTAssertEqual(Clipboard.pastedQuery("   \n "), "")
        XCTAssertEqual(Clipboard.pastedQuery(String(repeating: "a", count: 500)).count, 200)
    }

    func testAClipWithoutAHostStillDecodesAndEncodesWithoutTheKey() throws {
        let old = clip("old")
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sourceHost"),
                       "absent, not null: the index is rewritten ten thousand times")
        let back = try JSONDecoder().decode(Clipboard.Clip.self, from: data)
        XCTAssertNil(back.sourceHost)
        var hosted = old
        hosted.sourceHost = "example.com"
        let again = try JSONDecoder().decode(Clipboard.Clip.self, from: JSONEncoder().encode(hosted))
        XCTAssertEqual(again.sourceHost, "example.com")
    }
}

/// A card's line of text is cut from the front of the copy, not from a
/// folded copy of all of it, and must be the line it always was.
final class ClipboardPreviewTests: XCTestCase {
    /// What `preview(of:)` was before it stopped reading what it cuts off:
    /// fold the whole text, trim it, cut it.
    private func reference(_ text: String, limit: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count <= limit ? collapsed : String(collapsed.prefix(limit))
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Pieces that stress the trimming and the character count: every kind
    /// of whitespace, CRLF and its halves, marks that join the character
    /// before them, emoji that join with each other, and long runs.
    private static let pieces = [
        "a", "bc", "word", " ", "  ", "\t", "\n", "\r\n", "\r", "\n\n", "\u{00A0}", "\u{2028}", "\u{3000}",
        "e\u{0301}", "\u{0301}", "👩\u{200D}💻", "🇫🇷", "🇩🇪🇺🇸", "日本語", "ü", "\u{200B}", "-", ".",
        String(repeating: " ", count: 40), String(repeating: "x", count: 30),
    ]

    func testThePreviewIsWhatTheFoldedTextWouldHaveGiven() {
        var rng = SplitMix(state: 42)
        for _ in 0..<3_000 {
            let text = (0..<Int(rng.next() % 60)).map { _ in Self.pieces[Int(rng.next() % UInt64(Self.pieces.count))] }.joined()
            for limit in [0, 1, 2, 5, 17, 2000] {
                XCTAssertEqual(Clipboard.preview(of: text, limit: limit), reference(text, limit: limit),
                               "limit \(limit) of \(text.debugDescription)")
            }
        }
    }

    func testTheEdgesOfTheCut() {
        // Whitespace on both ends of text longer than the limit, and text
        // that is the limit exactly with whitespace after it.
        XCTAssertEqual(Clipboard.preview(of: "  \n abcdef \n ", limit: 3), "abc")
        XCTAssertEqual(Clipboard.preview(of: "abc" + String(repeating: " ", count: 100), limit: 3), "abc")
        XCTAssertEqual(Clipboard.preview(of: String(repeating: " ", count: 5_000)), "")
        XCTAssertEqual(Clipboard.preview(of: ""), "")
        XCTAssertEqual(Clipboard.preview(of: "a\r\nb\r\nc", limit: 3), "a\nb", "a CRLF is one character, so three of them reach a, CRLF and b")
        XCTAssertEqual(Clipboard.preview(of: "e\u{0301}x", limit: 1), "e\u{0301}", "a mark stays with its letter")
        // A CR before a CRLF folds into a CRLF of its own, which is one
        // character where the two were three scalars and two characters.
        XCTAssertEqual(Clipboard.preview(of: "a\r\r\nb", limit: 2), "a\r\n")
        XCTAssertEqual(Clipboard.preview(of: String(repeating: "x\r\r\n", count: 5_000), limit: 7),
                       String(repeating: "x\r\n", count: 3) + "x")
        let flags = String(repeating: "🇫🇷", count: 50)
        XCTAssertEqual(Clipboard.preview(of: flags, limit: 7), String(repeating: "🇫🇷", count: 7))
    }

    func testAHugeTextIsCutWithoutBeingReadWhole() {
        // Characters that need several scalars each, far more of them than
        // the limit and far more scalars than the first look takes.
        let text = String(repeating: "e\u{0301}\u{0302}\u{0303}\u{0304}\u{0305}\u{0306}\u{0307}\u{0308}", count: 30_000)
        let line = Clipboard.preview(of: text)
        XCTAssertEqual(line.count, 2000)
        XCTAssertEqual(line, String(text.prefix(2000)))
        let big = "  " + String(repeating: "word ", count: 4_000_000) + "  "
        let started = Date()
        XCTAssertEqual(Clipboard.preview(of: big).count, 2000)
        // A debug build is slow at anything; the fold of this text took
        // seconds there, and cutting a line from its front does not.
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
    }
}

/// Looking for an exclude pattern in a copy of megabytes searches its bytes
/// where that cannot give another answer, and everywhere else is what it
/// always was.
final class ClipboardPatternSearchTests: XCTestCase {
    private func reference(_ text: String, _ patterns: [String]) -> String? {
        let haystack = text.lowercased()
        return patterns.first { haystack.contains($0.lowercased()) }
    }

    private func filler(_ bytes: Int) -> String {
        String(repeating: "lorem ipsum dolor sit amet, consectetur adipiscing elit.\r\n", count: bytes / 58 + 1)
    }

    func testALongPlainTextIsSearchedLikeAShortOne() {
        let floor = Clipboard.fastSearchFloor
        let base = filler(floor + 1_000)
        XCTAssertGreaterThanOrEqual(base.utf8.count, floor)
        let cases: [(String, [String])] = [
            (base, ["hunter2"]),
            (base + "the Hunter2 password", ["nothing", "HUNTER2"]),
            (base + "ends with Needle", ["needle"]),
            ("Needle starts " + base, ["NEEDLE", "lorem"]),
            (base, ["amet, consectetur"]),
            (base, ["elit.\r"]),
            (base, ["elit.\r\nlorem"]),
            (base, ["elit.\n"]),
            (base, [""]),
            (base, ["x", ""]),
            (base + "ÜBER", ["über"]),
            (base + "naïve", ["naïve"]),
            (base + "tab\there", ["tab\there"]),
            (base + "SECRET", ["public", "secret", "other"]),
            (base + "SECRET", ["other", "secret", "public"]),
        ]
        for (text, patterns) in cases {
            XCTAssertEqual(Clipboard.firstExcludedPattern(in: text, of: patterns), reference(text, patterns),
                           "\(patterns) in …\(text.suffix(30).debugDescription)")
        }
    }

    func testShortTextsAndAnyOtherAnswerAreUnchanged() {
        for (text, patterns) in [("https://www.instagram.com/reel/abc", ["instagram.com"]),
                                 ("HTTPS://INSTAGRAM.COM", ["instagram.com"]),
                                 ("nothing here", ["instagram.com"]),
                                 ("Straße", ["strasse"]), ("İstanbul", ["i̇stanbul"]), ("", ["a"])] {
            XCTAssertEqual(Clipboard.firstExcludedPattern(in: text, of: patterns), reference(text, patterns))
        }
    }

    func testTheRefusalNamesThePatternWhicheverWayItWasFound() {
        let text = filler(Clipboard.fastSearchFloor + 1_000) + "api.Example.com/token"
        XCTAssertEqual(Clipboard.refusal(types: [], sourceBundleID: nil, text: text, bytes: text.utf8.count,
                                         excludedApps: [], excludedPatterns: ["example.org", "EXAMPLE.com"],
                                         maxItemBytes: 20_000_000),
                       .excludedPattern("EXAMPLE.com"))
    }
}
