import AppKit
import LodestarConfig
import LodestarCore

package struct StarLanding {
    package let frame: NSRect
    package let onDark: Bool

    package init(frame: NSRect, onDark: Bool) {
        self.frame = frame
        self.onDark = onDark
    }
}

package final class OpeningFilm: NSView {
    static let whole = NSSize(width: 1470, height: 956)
    private static let docked: CGFloat = 0.76
    private static let near: CGFloat = 3.2
    private static let nearest: CGFloat = 8
    private static let back: CGFloat = 0.98
    private static let backX: CGFloat = 14.7
    private static let dockY: CGFloat = 397.44
    static let full = NSRect(x: 90, y: 24, width: 1290, height: 494)
    static let left = NSRect(x: 90, y: 24, width: 800, height: 494)
    static let right = NSRect(x: 902, y: 24, width: 478, height: 494)
    static let windowCorner: CGFloat = 15
    private static let draftBox = NSRect(x: 305, y: 398, width: 860, height: 138)
    static let cardFoot: CGFloat = 528
    static let cardWidth: CGFloat = 216
    static let cardFrom: CGFloat = 384
    static let cardStep: CGFloat = 234
    private static let noteLine: CGFloat = 842
    private static let belowStage: CGFloat = 1010
    private static let noteHeight: CGFloat = 60
    private static let skip = NSRect(x: 1346, y: 900, width: 100, height: 36)
    static let tag = NSSize(width: 34, height: 31)
    static let home = "Lodestar lives up here."
    private static let uncovering: TimeInterval = 0.1
    private static let seedSize: CGFloat = 110
    private static let seedOverStar: CGFloat = 1.39
    private static let seedCorner: CGFloat = 26
    private static let seedCentre = NSPoint(x: 735, y: 478)
    private static let statusStar: CGFloat = 16.4
    private static let string = NSSize(width: 2.5, height: 30)
    private static let wordsFrom: CGFloat = 185
    private static let wordsRoom: CGFloat = 700
    private static let wordsEdge: CGFloat = 76
    private static let wordsLeast: CGFloat = 23
    private static let wordsGrow: CGFloat = 65
    private static let wordsUnder: CGFloat = 0.4

    let look = Piece.Look()
    let reel: Reel
    private let map: StarMap
    private let offered: StarMap
    let icons: [String: NSImage]
    private let spellsWell: Bool
    let keys: FilmKeyboard
    private let root = CALayer()
    enum Parting {
        case lifts
        case uncovers
    }

    var parting: (Parting) -> Void = { _ in }
    var hang: (String) -> NSView? = { _ in nil }
    private let stage: Piece
    private let scene: Piece
    let below: Piece
    let above: Piece
    private let skipper: Piece
    private var camera: Spring!
    private var turn: Spring!
    private var dusk: Spring!
    private var fit: CGFloat = 1
    var mail: FilmMail?
    private var notes: FilmWindow?
    private var draft: FilmDraft?
    var cards: [FilmStamp] = []
    var tags: [FilmStamp] = []
    private var note: FilmStamp?
    private var spoken: Spoken?
    private var waved = false
    private var mapped = false
    private var unlitUntil: TimeInterval = 0
    private var door: FilmDoor?
    private(set) var isEnding = false
    private var busyUntil: TimeInterval = 0
    private var flight: Spring?
    private var landingInk: NSColor?
    private(set) var isBusy = false
    private(set) var isClosing = false
    private(set) var says = ""

    private final class Spoken {
        let holder: Piece
        let zoom: CGFloat
        let height: CGFloat
        var words: [Spring] = []

        init(holder: Piece, zoom: CGFloat, height: CGFloat) {
            self.holder = holder
            self.zoom = zoom
            self.height = height
        }
    }

    package init(_ opening: Opening = .lodestar, map: StarMap, offered: StarMap, editor: Bool, icon: (String) -> NSImage? = { _ in nil }) {
        self.map = map
        self.offered = offered
        spellsWell = !editor
        icons = Dictionary(uniqueKeysWithValues: ["Mail", "Notes", "Safari", "Maps"].compactMap { name in icon(name).map { (name, $0) } })
        reel = Reel(calm: Motion.reduced)
        stage = Piece(look, fill: BarTheme.stageFill)
        let size = NSRect(origin: .zero, size: Self.whole)
        scene = Piece(look, size)
        below = Piece(look, size)
        above = Piece(look, size)
        skipper = Piece(look, Self.skip)
        keys = FilmKeyboard(look: look, reel: reel, starOnLeft: map.trigger == .leftCommand)
        super.init(frame: size)
        look.view = self
        layer = root
        wantsLayer = true
        for piece in [stage, scene] {
            root.addSublayer(piece)
        }
        for piece in [keys.board, below, above, skipper] {
            scene.addSublayer(piece)
        }
        skipper.draw { canvas in
            let word = BarTheme.width(of: "Skip", in: .body, night: BarTheme.isNight(canvas.effectiveAppearance))
            canvas.words("Skip", in: canvas.bounds, color: BarTheme.stageInk, align: .right, centred: true)
            canvas.legend("esc", in: NSRect(x: 0, y: 0, width: canvas.bounds.width - word - Grid.part, height: Self.tag.height))
        }
        door = FilmDoor.make(opening, film: self)
        let start = door == nil ? Self.aim(Self.seedCentre, keys.centre("star"), Self.nearest) : Self.sunk
        camera = Spring(reel, start) { [weak self] _ in
            self?.film()
        }
        turn = Spring(reel, [Mark.turn.y, Mark.turn.x].map { CGFloat($0) }) { _ in }
        dusk = Spring(reel, [1]) { [weak self] in self?.stage.dim(to: $0[0]) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        fill(in: bounds)
        film()
        frame(0)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let grain = window.backingScaleFactor * fit
        guard grain != look.grain || !isClosing else { return }
        look.grain = grain
        repaint()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaint()
    }

    private func repaint() {
        still {
            stage.changeAppearance()
            scene.changeAppearance()
        }
    }

    func fill(in room: NSRect) {
        fit = min(room.width / Self.whole.width, room.height / Self.whole.height)
        look.grain = (window?.backingScaleFactor ?? 2) * fit
        still {
            stage.place(NSRect(origin: .zero, size: frame.size))
            scene.position = CGPoint(x: (room.midX - Self.whole.width * fit / 2).rounded(), y: (room.midY - Self.whole.height * fit / 2).rounded())
            scene.scale(fit)
        }
    }

    func skips(_ point: NSPoint) -> Bool {
        let near = scene.convert(convert(point, from: nil), from: root)
        return Self.skip.insetBy(dx: -Grid.section, dy: -Grid.section).contains(near)
    }

    private func still(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    func advance(by seconds: TimeInterval) {
        still {
            reel.advance(by: seconds)
            frame(seconds)
        }
    }

    private func frame(_ seconds: TimeInterval) {
        mail?.beat()
        draft?.beat()
        door?.beat()
        keys.beat()
        var pose = (x: Double(turn.at[1]), y: Double(turn.at[0]), z: Mark.turn.z)
        if !reel.calm, turn.isSettled, seconds > 0 {
            turn.put([turn.at[0] + 7.2 * seconds, turn.at[1]])
            pose.x += cos(reel.time / 1.9) * 5
        }
        let ink = landingInk, away = flight.map { 1 - min(1, max(0, $0.at[5])) } ?? 0
        let color = ink.map { ink in BarTheme.dynamic { _ in BarTheme.accent.blended(withFraction: away, of: ink) ?? ink } }
        keys.drawMark(pose, zoom: camera.at[0], color: color ?? BarTheme.accent)
    }

    private func film() {
        guard let camera else { return }
        keys.board.scale(camera.at[0])
        keys.board.position = shift
        layWords()
    }

    private static func aim(_ screen: CGPoint, _ point: CGPoint, _ zoom: CGFloat) -> [CGFloat] {
        [zoom, screen.x - point.x * zoom, screen.y - point.y * zoom]
    }

    private static let dock = [docked, whole.width / 2 * (1 - docked), dockY]
    private static let sunk = [docked, whole.width / 2 * (1 - docked), whole.height]

    func dock() {
        camera.go(Self.dock, Spring.Pull(90, 16))
    }

    private var shift: CGPoint {
        Spring.box(Array(camera.at.dropFirst())).origin
    }

    func spot(_ name: String) -> NSRect {
        let face = keys.face(name), zoom = camera.at[0]
        return NSRect(x: shift.x + face.minX * zoom, y: shift.y + face.minY * zoom, width: face.width * zoom, height: face.height * zoom)
    }

    var keyCorner: CGFloat {
        BarTheme.capRadius * camera.at[0]
    }
}

extension OpeningFilm {
    private static func glyph(_ zoom: CGFloat) -> CGFloat {
        wordsLeast + max(0, zoom - docked) / (near - docked) * wordsGrow
    }

    private func layWords() {
        guard let spoken else { return }
        let zoom = camera.at[0]
        let grow = (Self.glyph(zoom) / zoom) / (Self.glyph(spoken.zoom) / spoken.zoom)
        spoken.holder.scale(grow)
        spoken.holder.position = CGPoint(x: max(Grid.section / max(zoom, 1), (Self.wordsEdge - camera.at[1]) / zoom - Self.wordsFrom),
                                         y: (FilmKeyboard.unit - spoken.height * grow) / 2)
    }

    private func hush() {
        guard let old = spoken else { return }
        spoken = nil
        for word in old.words {
            word.go([word.at[0], word.to[1] - FilmKeyboard.unit * 1.3], Spring.Pull(260, 32))
        }
        reel.after(0.3) { old.holder.removeFromSuperlayer() }
    }

    func speak(_ text: String, _ under: String = "") {
        hush()
        says = [text, under].filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { return }
        reel.after(reel.calm ? 0 : 0.12, passing: true) { [weak self] in self?.rise(text, under) }
    }

    private func rise(_ text: String, _ under: String) {
        let zoom = camera.to[0], night = look.isNight
        var size = Self.glyph(zoom) / zoom
        func wide(_ text: String, _ font: NSFont) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        if zoom < 1.2 {
            size *= min(1, Self.wordsRoom / wide(text, BarTheme.spokenFont(size: size, strong: true, night: night)))
        }
        let big = BarTheme.spokenFont(size: size, strong: true, night: night)
        let small = BarTheme.spokenFont(size: max(BarTheme.Scale.body / zoom, size * Self.wordsUnder), strong: false, night: night)
        let first = ceil(big.ascender - big.descender), second = ceil(small.ascender - small.descender)
        let holder = Piece(look)
        let made = Spoken(holder: holder, zoom: zoom, height: under.isEmpty ? first : first + second)
        func set(_ line: String, _ font: NSFont, _ color: NSColor, top: CGFloat, height: CGFloat, delay: TimeInterval, each: TimeInterval) {
            var x: CGFloat = 0
            for (index, word) in line.split(separator: " ").enumerated() {
                let text = String(word)
                let width = wide(text, font)
                let piece = Piece(look, NSRect(x: x, y: top, width: ceil(width) + Grid.hair, height: height))
                piece.draw(grain: look.grain * max(1, zoom)) { canvas in
                    canvas.set(text, font: font, color: color)
                }
                holder.addSublayer(piece)
                let rise = Spring(reel, [x, top + FilmKeyboard.unit]) { [weak piece] in piece?.position = CGPoint(x: $0[0], y: $0[1]) }
                made.words.append(rise)
                let to = [x, top]
                reel.after(reel.calm ? 0 : delay + each * Double(index), passing: true) { rise.go(to, Spring.Pull(210, 23)) }
                x += width + wide(" ", font)
            }
        }
        set(text, big, BarTheme.ink, top: 0, height: first, delay: 0, each: 0.038)
        set(under, small, BarTheme.secondaryColor, top: first, height: second, delay: 0.22, each: 0.03)
        keys.words.addSublayer(holder)
        spoken = made
        layWords()
    }
}

extension OpeningFilm {
    func show(_ run: OpeningRun) {
        still {
            setAccessibilityLabel([run.scene.say, run.scene.sub].filter { !$0.isEmpty }.joined(separator: " "))
            if run.scene.beat == .star, run.starDown {
                begin()
            }
            if run.mapUp {
                rollOut()
            }
            door?.show(run)
            guard !isBusy, !isClosing, reel.time >= unlitUntil else { return }
            keys.light(wanted(run), named: run.starReady)
        }
    }

    private func wanted(_ run: OpeningRun) -> [String] {
        guard door == nil || !run.done else { return [] }
        guard !run.wantsStar, let step = run.expected else { return run.done ? [] : ["star"] }
        switch step {
        case .star, .holdStar: return ["star"]
        case let .press(key, _, shift, command):
            return (shift ? ["shift"] : []) + (command ? ["command"] : []) + [key]
        case let .hold(key): return [key]
        case let .type(word): return word.dropFirst(run.typed.count).first.map { [String($0)] } ?? []
        }
    }

    func star(down: Bool) {
        still {
            keys.hold("star", down)
            if down {
                spin(1)
            }
        }
    }

    func strike(_ name: String, shift: Bool, command: Bool) {
        still {
            if shift {
                keys.tap("shift")
            }
            if command {
                keys.tap("command")
            }
            keys.hold(name, true)
        }
    }

    func lift(_ name: String) {
        still { keys.hold(name, false) }
    }

    func act(_ steps: [Opening.Step]) {
        still {
            for step in steps {
                switch step {
                case .star, .holdStar:
                    keys.tap("star")
                case let .press(key, star, shift, command):
                    for (name, on) in [("star", star), ("shift", shift), ("command", command), (key, true)] where on {
                        keys.tap(name)
                    }
                case let .hold(key):
                    keys.hold(key, true)
                    reel.after(Self.heldFor) { [weak self] in self?.keys.hold(key, false) }
                case let .type(word):
                    for (index, letter) in word.enumerated() {
                        reel.after(Double(index) * Self.typeEvery) { [weak self] in self?.keys.tap(String(letter)) }
                    }
                }
            }
        }
    }

    private static let heldFor: TimeInterval = 0.7
    private static let typeEvery: TimeInterval = 0.05

    private func spin(_ turns: CGFloat) {
        turn.go([turn.to[0] + 120 * turns, CGFloat(Mark.turn.x)], Spring.Pull(70, 9))
    }

    func enter(_ run: OpeningRun, then: @escaping () -> Void = {}) {
        still {
            door?.typed = ""
            open(run.scene.beat, run.scene)
        }
        let wait = busyUntil - reel.time
        guard door != nil, wait > 0 else {
            show(run)
            then()
            return
        }
        isBusy = true
        show(run)
        reel.after(wait) { [weak self] in
            guard let self else { return }
            isBusy = false
            then()
        }
    }

    private func open(_ beat: Opening.Beat, _ scene: Opening.Scene) {
        switch beat {
        case .star:
            keys.sharpen(Self.near)
            turn.go([turn.to[0] + 300, CGFloat(Mark.turn.x)], Spring.Pull(14, 7))
            reel.after(reel.calm ? 0 : 0.35, passing: true) { [weak self] in self?.settleOnStar() }
            reel.after(reel.calm ? 0 : 0.97, passing: true) { [weak self] in self?.speak(scene.say, scene.sub) }
            return
        case .letter:
            keys.sharpen(Self.letterZoom)
            camera.go(letterAim, Spring.Pull(50, 14))
        case .mark, .marked:
            if let notes {
                self.notes = nil
                home(notes, to: "n")
                mail?.squeeze(false)
                mail?.window.box.go(FilmWindow.values(Self.full, Self.windowCorner), Spring.Pull(130, 20))
            }
            reel.after(reel.calm ? 0 : 0.32, passing: true) { [weak self] in self?.mail?.doubt() }
            if beat == .marked {
                reel.after(reel.calm ? 0 : 0.7, passing: true) { [weak self] in self?.tagWord() }
            }
        case .hold:
            camera.go([1, 0, 26], Spring.Pull(60, 15))
        case .apps:
            keys.relabel(to: labels(offered))
            raise(scene.say, [("⏎", "Yes", true), ("esc", "Not now", false)])
            skipper.isHidden = true
            return
        case .end:
            raise(scene.say, [("⏎", "", true)])
            return
        case .keys:
            showDoorKeys(scene)
            return
        default: door?.open(beat)
        }
        speak(scene.say, scene.sub)
    }

    private static let letterZoom: CGFloat = 1.72
    private static let leftZoom: CGFloat = 1.6
    private static let starSpot = NSPoint(x: 1015, y: 612)
    private static let leftStarSpot = NSPoint(x: 250, y: 612)
    private static let letterSpot = NSPoint(x: 985, y: 672)
    private static let leftLetterSpot = NSPoint(x: 110, y: 672)

    private var onLeft: Bool {
        map.trigger == .leftCommand
    }

    private var letterAim: [CGFloat] {
        onLeft ? Self.aim(Self.leftLetterSpot, keys.centre("star"), Self.leftZoom) : Self.aim(Self.letterSpot, keys.centre("star"), Self.letterZoom)
    }

    private func settleOnStar() {
        camera.go(Self.aim(onLeft ? Self.leftStarSpot : Self.starSpot, keys.centre("star"), Self.near), Spring.Pull(30, 10.4))
    }

    private func begin() {
        guard !waved else { return }
        waved = true
        reel.dropPassing()
        spin(3)
        busyUntil = reel.time + 1.65
        reel.after(reel.calm ? 0 : 0.14) { [weak self] in
            guard let self else { return }
            keys.wave { _ in }
            camera.go([Self.back, Self.backX, 38.96], Spring.Pull(42, 12.6))
            speak("Everything starts here.")
        }
    }

    private func rollOut() {
        guard !mapped else { return }
        mapped = true
        busyUntil = reel.time + 1.5
        spread(labels(map))
        let keep = map.keep
        keys.showFooter { canvas in
            var parts: [(keys: [String], word: String)] = [(["star", "?"], "Every key")]
            if keep {
                parts.insert((["⇧", "⌘", "v"], "Keep"), at: 0)
            }
            canvas.legends(parts, cap: Self.tag)
        }
    }

    private func spread(_ labels: [String: FilmKeyboard.Label]) {
        speak("")
        camera.go([Self.back, Self.backX, -42], Spring.Pull(70, 16))
        keys.narrow()
        keys.wave { [weak self] name in self?.keys.relabel(name, to: labels[name]) }
    }

    private static let waveEnds: TimeInterval = 1.45

    private func showDoorKeys(_ scene: Opening.Scene) {
        guard let door else { return }
        isEnding = true
        door.fold()
        unlitUntil = reel.time + Self.waveEnds
        reel.after(reel.calm ? 0 : 0.3) { [weak self] in
            guard let self, !isClosing else { return }
            spread(door.labels)
        }
        reel.after(reel.calm ? 0 : 0.75) { [weak self] in
            guard let self, !isClosing else { return }
            raise(scene.say, [("⏎", scene.sub, true)])
        }
        reel.after(Self.waveEnds) { [weak self] in
            guard let self, !isClosing else { return }
            keys.light(["return"])
        }
    }

    func depart() {
        isClosing = true
        still {
            reel.dropPassing()
            keys.light([])
            skipper.isHidden = true
            note?.go(CGPoint(x: Self.whole.width / 2, y: Self.belowStage), 1, .leaving)
            camera.go([Self.back, Self.backX, Self.whole.height], Spring.Pull(120, 20))
            dusk.go([0], Spring.Pull(120, 22))
        }
    }

    private func labels(_ map: StarMap) -> [String: FilmKeyboard.Label] {
        var out = map.names.mapValues { FilmKeyboard.Label.name($0) }
        out["rightShift"] = out["shift"]
        let room = (FilmKeyboard.unit - Grid.part) * BarTheme.Role.heading.size / BarTheme.Role.emphasis.size
        for (key, apps) in map.apps where !apps.isEmpty {
            out[key] = FilmKeyboard.Label(lines: StarMapView.lines(apps, room: room), icons: Array(apps.compactMap(\.icon).prefix(map.mostIcons)))
        }
        out["space"] = out["space"] ?? FilmKeyboard.Label()
        return out
    }
}

extension OpeningFilm {
    func finish(_ run: OpeningRun, then: @escaping () -> Void) {
        let beat = run.scene.beat
        isBusy = true
        still {
            reel.dropPassing()
            reel.after(0.09) { [weak self] in
                guard let self, isBusy else { return }
                keys.light([])
            }
            play(beat)
        }
        reel.after(max(0, busyUntil - reel.time)) { [weak self] in
            self?.isBusy = false
            then()
        }
    }

    func lasts(_ seconds: TimeInterval) {
        busyUntil = reel.time + seconds
    }

    private func play(_ beat: Opening.Beat) {
        switch beat {
        case .star: begin()
        case .letter: openMail()
        case .beside: openNotes()
        case .speak: openDraft()
        case .land: landDraft()
        case .mark:
            mail?.doubt()
            keys.teach("tab", .name("Editor"))
            tagWord()
            lasts(0.42)
        case .fix, .marked:
            mail?.mend()
            clearTags()
            lasts(1)
        case .keep: openCards()
        case .paste: paste()
        case .click: letterEverything()
        case .send: send()
        case .hold: rollOut()
        case .apps, .end, .keys: lasts(0)
        default: door?.play(beat)
        }
    }

    private func label(_ app: String) -> FilmKeyboard.Label {
        .name(app, icon: icons[app])
    }

    func home(_ window: FilmWindow, to name: String) {
        window.shrink(to: spot(name), corner: keyCorner)
        reel.after(reel.calm ? 0 : 0.33) { [weak self] in
            window.sheet.removeFromSuperlayer()
            self?.keys.push(name)
        }
    }

    private func openMail() {
        keys.teach("m", label("Mail"))
        let made = FilmMail(look, reel: reel, from: spot("m"), corner: keyCorner, spellsWell: spellsWell)
        mail = made
        below.addSublayer(made.window.sheet)
        made.window.box.go(FilmWindow.values(Self.full, Self.windowCorner), Spring.Pull(105, 17.5))
        camera.go(Self.dock, Spring.Pull(105, 19))
        reel.after(0.9) { [weak self] in self?.keys.sharpen(1) }
        speak("That’s Mail.")
        lasts(1.15)
    }

    private func openNotes() {
        keys.teach("n", label("Notes"))
        keys.teach("shift", .name("Beside"))
        let made = FilmNotes.window(look, reel: reel, from: spot("n"), corner: keyCorner)
        notes = made
        below.addSublayer(made.sheet)
        made.box.go(FilmWindow.values(Self.right, Self.windowCorner), Spring.Pull(130, 19))
        mail?.squeeze(true)
        mail?.window.box.go(FilmWindow.values(Self.left, Self.windowCorner), Spring.Pull(130, 20))
        speak("Side by side.")
        lasts(1.25)
    }

    static let dictated = "Dinner is at eight, and the table is under my name."

    private func openDraft() {
        keys.teach(".", .name("Speak"))
        let made = FilmDraft(look, reel: reel, from: spot("."), corner: keyCorner, icon: icons["Mail"])
        draft = made
        above.addSublayer(made.window.sheet)
        made.window.box.go(FilmWindow.values(Self.draftBox, FilmDraft.size.height / 4), Spring.Pull(170, 21))
        made.listens = true
        speak("Listening.")
        var at: TimeInterval = 0.48
        for word in Self.dictated.split(separator: " ") {
            reel.after(at) { made.hear(String(word)) }
            at += word.hasSuffix(",") ? 0.33 : 0.15
        }
        reel.after(at) { made.listens = false }
        lasts(at + 0.38)
    }

    func fly(_ text: String, from: CGPoint, role: BarTheme.Role, color: NSColor, landed: @escaping () -> Void) {
        guard let mail else { return }
        let night = look.isNight
        let size = NSSize(width: BarTheme.width(of: text, in: .field, night: night) + Grid.close, height: FilmMail.lineHeight)
        let scale = role.size / BarTheme.Role.field.size
        let start = CGPoint(x: from.x + size.width * scale / 2, y: from.y + size.height * scale / 2)
        let stamp = FilmStamp(look, reel: reel, size: size, centre: start, scale: scale) { $0.line(text, at: .zero, role: .field, color: color) }
        above.addSublayer(stamp.piece)
        let to = mail.lineSpot
        stamp.go(CGPoint(x: to.x + size.width / 2, y: to.y + size.height / 2), 1, .flying)
        reel.after(reel.calm ? 0 : 0.14) { [weak stamp] in stamp?.piece.draw { $0.line(text, at: .zero, role: .field, color: BarTheme.desk(\.ink)) } }
        reel.after(reel.calm ? 0 : 0.48) {
            _ = stamp
            landed()
            stamp.piece.removeFromSuperlayer()
        }
    }

    private func landDraft() {
        guard let draft, let mail else { return }
        self.draft = nil
        draft.empty()
        mail.newLine()
        fly(Self.dictated, from: draft.textSpot, role: .field, color: BarTheme.ink) { mail.add(Self.dictated) }
        home(draft.window, to: ".")
        lasts(0.85)
    }

    func stampTag(_ letter: String, from key: String, to corner: CGPoint, lit: Bool = false) {
        let size = NSSize(width: Self.tag.width, height: Self.tag.height + Ceramic.Side.row)
        let start = spot(key)
        let stamp = FilmStamp(look, reel: reel, size: size, centre: CGPoint(x: start.midX, y: start.midY), scale: 0.5) {
            $0.legend(letter, in: NSRect(origin: .zero, size: Self.tag), lit: lit)
        }
        above.addSublayer(stamp.piece)
        stamp.go(CGPoint(x: corner.x + size.width / 2, y: corner.y + size.height / 2), 1, .landing)
        tags.append(stamp)
    }

    func clearTags() {
        for (index, tag) in tags.enumerated() {
            reel.after(Double(index) * 0.016) { tag.leave() }
            reel.after(0.4) { tag.piece.removeFromSuperlayer() }
        }
        tags = []
    }

    private func tagWord() {
        guard let mail, tags.isEmpty else { return }
        stampTag("j", from: "tab", to: CGPoint(x: mail.wordSpot.x - Self.tag.width / 2, y: mail.wordSpot.y - Self.tag.height - Grid.tight))
    }

    typealias Copied = (letter: String, text: String, from: String, ago: String, height: CGFloat)
    static let copied: [Copied] = [
        ("j", "14 Harbor Street", "Maps", "just now", 216), ("k", "Table for four, Friday at eight", "Notes", "1m ago", 202),
        ("l", "harborhouse.com", "Safari", "8m ago", 190), (";", "The blue one, please", "Messages", "40m ago", 180),
    ]

    func openCards() {
        for (index, copy) in Self.copied.enumerated() {
            reel.after(Double(index) * 0.07) { [weak self] in self?.deal(index, copy) }
        }
        lasts(0.75)
    }

    private func deal(_ index: Int, _ copy: Copied) {
        let start = spot("v")
        let size = NSSize(width: Self.cardWidth, height: copy.height + Ceramic.Side.stage)
        let stamp = FilmStamp(look, reel: reel, size: size, centre: CGPoint(x: start.midX, y: start.midY), scale: start.width / Self.cardWidth, paint: Self.card(copy, on: copy.letter, chosen: index == 0))
        above.insertSublayer(stamp.piece, at: 0)
        stamp.go(CGPoint(x: Self.cardFrom + CGFloat(index) * Self.cardStep, y: Self.cardFoot - copy.height / 2), 1, .dealt)
        cards.append(stamp)
    }

    func relabelCard(_ index: Int, copy: Int) {
        cards[index].piece.draw(Self.card(Self.copied[copy], on: Self.copied[index].letter, chosen: false))
    }

    private static func card(_ copy: Copied, on letter: String, chosen: Bool) -> (Canvas) -> Void {
        { canvas in
            let box = NSRect(x: 0, y: 0, width: canvas.bounds.width, height: copy.height)
            canvas.slab(box, chosen ? .star : .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
            let inner = box.insetBy(dx: Grid.group + Grid.hair, dy: Grid.group)
            canvas.legend(letter, in: NSRect(origin: inner.origin, size: Self.tag), lit: chosen)
            canvas.words(copy.text, in: NSRect(x: inner.minX, y: inner.minY + Grid.column, width: inner.width, height: inner.height), role: .title,
                         color: chosen ? BarTheme.slabInk : BarTheme.ink)
            let foot = NSRect(x: inner.minX, y: inner.maxY - Grid.section, width: inner.width, height: Grid.section)
            for (text, align) in [(copy.from, Canvas.Align.left), (copy.ago, .right)] {
                canvas.words(text, in: foot, role: .meta, color: chosen ? BarTheme.slabQuiet : BarTheme.secondaryColor, align: align, centred: true)
            }
        }
    }

    func paste() {
        guard let mail, let first = cards.first else { return }
        let copy = Self.copied[0]
        mail.newLine()
        let corner = CGPoint(x: first.at.at[0] - Self.cardWidth / 2 + Grid.group + Grid.hair, y: first.at.at[1] - copy.height / 2 + Grid.column + Grid.group)
        fly(copy.text, from: corner, role: .title, color: BarTheme.slabInk) { mail.add(copy.text) }
        sweepCards()
        lasts(0.95)
    }

    func sweepCards() {
        let key = spot("v")
        for (index, card) in cards.reversed().enumerated() {
            reel.after(reel.calm ? 0 : 0.09 + Double(index) * 0.055) {
                card.go(CGPoint(x: key.midX, y: key.midY), 0, .homeward)
            }
            reel.after(0.7) { card.piece.removeFromSuperlayer() }
        }
        cards = []
    }

    private func letterEverything() {
        guard let mail else { return }
        keys.teach(";", .name("Click"))
        var spots = [("F", CGPoint(x: mail.sendSpot.x - Grid.part, y: mail.sendSpot.y - Grid.part))]
        for (index, letter) in ["A", "S", "D", "G", "H", "J"].enumerated() {
            spots.append((letter, mail.rowSpot(index)))
        }
        for (index, (letter, spot)) in spots.enumerated() {
            reel.after(Double(index) * 0.048) { [weak self] in self?.stampTag(letter, from: ";", to: spot, lit: index == 0) }
        }
        lasts(0.62)
    }

    private func send() {
        guard let mail else { return }
        mail.press(true)
        reel.after(0.15) { [weak self] in
            self?.clearTags()
            mail.press(false)
            mail.send()
            self?.speak("Sent.")
        }
        reel.after(0.77) { [weak self] in
            self?.mail = nil
            self?.home(mail.window, to: "m")
        }
        lasts(1.4)
    }
}

extension OpeningFilm {
    private func raise(_ words: String, _ answers: [(key: String, word: String, lit: Bool)]) {
        let night = look.isNight
        func wide(_ text: String, _ role: BarTheme.Role) -> CGFloat {
            BarTheme.width(of: text, in: role, night: night)
        }
        func cap(_ key: String) -> CGFloat {
            max(Self.tag.width, wide(key, .emphasis) + Grid.group)
        }
        let room = answers.reduce(wide(words, .title)) { $0 + Grid.section + cap($1.key) + ($1.word.isEmpty ? 0 : Grid.close + wide($1.word, .title)) }
        let size = NSSize(width: room + Grid.section * 2, height: Self.noteHeight)
        note?.piece.removeFromSuperlayer()
        let made = FilmStamp(look, reel: reel, size: size, centre: CGPoint(x: Self.whole.width / 2, y: Self.belowStage), scale: 1) { canvas in
            canvas.fill(canvas.bounds, BarTheme.paneFill, radius: Self.noteHeight / 2)
            var x = Grid.section
            func say(_ text: String) {
                canvas.words(text, in: NSRect(x: x, y: 0, width: wide(text, .title) + Grid.hair, height: canvas.bounds.height), role: .title, centred: true)
                x += wide(text, .title)
            }
            say(words)
            for answer in answers {
                x += Grid.section
                let face = NSRect(x: x, y: (canvas.bounds.height - Self.tag.height - Ceramic.Side.row) / 2, width: cap(answer.key), height: Self.tag.height)
                canvas.legend(answer.key, in: face, lit: answer.lit)
                x += face.width
                if !answer.word.isEmpty {
                    x += Grid.close
                    say(answer.word)
                }
            }
        }
        above.addSublayer(made.piece)
        made.go(CGPoint(x: Self.whole.width / 2, y: Self.noteLine), 1, .dealt)
        note = made
        says = words
    }

    func close(_ landing: StarLanding?, then: @escaping () -> Void) {
        guard !isClosing else { return }
        isClosing = true
        still {
            reel.dropPassing()
            keys.light([])
            skipper.isHidden = true
            note?.go(CGPoint(x: Self.whole.width / 2, y: Self.belowStage), 1, .leaving)
            keys.gather()
            spin(6)
        }
        reel.after(reel.calm ? 0 : 0.5) { [weak self] in self?.seed(landing, then) }
    }

    private func seed(_ landing: StarLanding?, _ then: @escaping () -> Void) {
        let pane = keys.board.convert(keys.paneFrame, to: scene)
        let sheet = Piece(look, pane, fill: BarTheme.paneFill)
        above.addSublayer(sheet)
        above.addSublayer(keys.mark)
        keys.mark.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        keys.clearPane()
        camera.put([1, 0, 0])
        let flight = Spring(reel, [pane.midX, pane.midY, pane.width, pane.height, Self.seedCorner, 1]) { [weak self] in
            guard let self else { return }
            let around = Spring.box($0)
            let box = around.offsetBy(dx: -around.width / 2, dy: -around.height / 2)
            sheet.place(box)
            sheet.cornerRadius = max(0, min($0[4], box.height / 2))
            sheet.dim(to: $0[5])
            keys.mark.position = CGPoint(x: box.midX, y: box.midY)
            keys.mark.scale(max(0, min(1, box.height / Self.seedOverStar / FilmKeyboard.star)))
        }
        self.flight = flight
        flight.go([Self.seedCentre.x, Self.seedCentre.y, Self.seedSize, Self.seedSize, Self.seedCorner, 1], Spring.Pull(120, 17))
        reel.after(reel.calm ? 0.3 : 0.82) { [weak self] in self?.leave(landing, then) }
    }

    private func leave(_ landing: StarLanding?, _ then: @escaping () -> Void) {
        parting(.lifts)
        reel.after(Self.uncovering) { [weak self] in
            self?.parting(.uncovers)
            self?.dusk.go([0], Spring.Pull(40, 13))
        }
        guard let landing, let window, window.frame.contains(landing.frame) else {
            flight?.go([Self.seedCentre.x, Self.seedCentre.y, 0, 0, 0, 1], Spring.Pull(200, 28))
            reel.after(0.5, then)
            return
        }
        let icon = scene.convert(convert(window.convertFromScreen(landing.frame), from: nil), from: root)
        landingInk = BarTheme.desk { _ in landing.onDark ? Palette.deskDay.buttonInk : Palette.deskDay.ink }
        let size = Self.statusStar * Self.seedOverStar / fit
        reel.after(reel.calm ? 0 : 0.2) { [weak self] in
            self?.flight?.go([icon.midX, icon.midY, size, size, size / 2, 0], Spring.Pull(95, 17))
            self?.spin(4)
        }
        reel.after(reel.calm ? 0 : 1.1) { [weak self] in self?.point(at: icon) }
        reel.after(4, then)
    }

    private func point(at icon: NSRect) {
        let top = icon.maxY + Grid.close
        let string = Piece(look, NSRect(x: icon.midX - Self.string.width / 2, y: top, width: Self.string.width, height: 0), fill: BarTheme.accent)
        above.addSublayer(string)
        let drop = Spring(reel, [0]) { [weak string] in
            string?.place(NSRect(x: icon.midX - Self.string.width / 2, y: top, width: Self.string.width, height: Self.string.height * $0[0]))
        }
        drop.go([1], Spring.Pull(260, 28))
        says = Self.home
        guard let sign = hang(Self.home) else { return }
        let end = scene.convert(NSPoint(x: icon.midX, y: top + Self.string.height), to: root)
        let x = min(end.x - Grid.margin, bounds.width - Grid.close - sign.frame.width).rounded()
        let rise = Spring(reel, [end.y - Grid.close]) { [weak sign] in sign?.setFrameOrigin(NSPoint(x: x, y: $0[0])) }
        rise.go([end.y], .pointing)
    }
}
