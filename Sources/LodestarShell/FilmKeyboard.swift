import AppKit
import LodestarConfig
import LodestarCore

final class FilmKeyboard {
    static let whole = NSSize(width: 1470, height: 896)
    static let unit: CGFloat = 84
    static let rise: CGFloat = 5
    static let gap = Grid.close
    private static let row: CGFloat = 96
    private static let start = NSPoint(x: 72, y: 214)
    private static let pane = NSRect(x: 48, y: 190, width: 1374, height: 516)
    private static let footed = NSRect(x: 48, y: 190, width: 1374, height: 566)
    private static let paneRadius: CGFloat = 30
    private static let wideFrom: CGFloat = 185
    private static let eye: CGFloat = 1500
    static let star: CGFloat = 58
    private static let foot: CGFloat = 712

    enum State: Equatable {
        case sunk
        case up
        case lit
    }

    struct Label: Equatable {
        var lines: [StarMapView.Line] = []
        var icons: [NSImage] = []

        static func name(_ name: String, icon: NSImage? = nil) -> Label {
            Label(lines: [StarMapView.Line(text: name)], icons: [icon].compactMap(\.self))
        }
    }

    final class Cap {
        let name: String
        let legend: String
        let low: Bool
        let home: NSRect
        let holder: Piece
        let side: Piece
        let face: Piece
        var lift: Spring!
        var place: Spring!
        var state = State.sunk
        var label = Label()
        var held = false
        var waving = false
        var isPlain = false

        init(name: String, legend: String, low: Bool, home: NSRect, look: Piece.Look) {
            self.name = name
            self.legend = legend
            self.low = low
            self.home = home
            let face = NSRect(origin: .zero, size: home.size)
            holder = Piece(look, home)
            side = Piece(look, face, fill: BarTheme.sideFill, radius: BarTheme.capRadius)
            self.face = Piece(look, face)
            holder.addSublayer(side)
            holder.addSublayer(self.face)
        }

        var isWaved: Bool {
            name != "star" && name != "space" && name != "arrows"
        }
    }

    private static let legends = ["tab": "⇥", "return": "⏎", "left": "←", "right": "→", "shift": "shift", "rightShift": "shift",
                                  "control": "⌃", "option": "⌥", "rightOption": "⌥", "command": "⌘", "star": "", "capsLock": "caps lock"]
    private static let lowKeys: Set = ["delete", "capsLock", "fn", "control", "option", "rightOption", "command"]

    private static func rows(starOnLeft: Bool) -> [[(String, CGFloat)]] {
        func plain(_ keys: String) -> [(String, CGFloat)] {
            keys.map { (String($0), 1) }
        }
        return [
            plain("`1234567890-=") + [("delete", 1.5)],
            [("tab", 1.5)] + plain("qwertyuiop[]\\"),
            [("capsLock", 1.75)] + plain("asdfghjkl;'") + [("return", 1.75)],
            [("shift", 2.25)] + plain("zxcvbnm,./") + [("rightShift", 2.25)],
            [("fn", 1), ("control", 1), ("option", 1), (starOnLeft ? "star" : "command", 1.25), ("space", 5),
             (starOnLeft ? "command" : "star", 1.25), ("rightOption", 1), ("left", 1), ("arrows", 1), ("right", 1)],
        ]
    }

    let board: Piece
    let mark: Piece
    private let tilt: Piece
    private let ground: Piece
    private let footer: Piece
    private let plate: Piece
    private let reel: Reel
    private let look: Piece.Look
    private let starOnLeft: Bool
    private let caps: [String: Cap]
    private var lean: Spring!
    private var width: Spring!
    private var floor: Spring!
    private var learned: Set<String> = ["star"]
    private var lit: [String] = []
    private var closeGrain: CGFloat = 1
    private var nudge: TimeInterval = 0
    let words: Piece

    init(look: Piece.Look, reel: Reel, starOnLeft: Bool) {
        self.look = look
        self.reel = reel
        self.starOnLeft = starOnLeft
        let size = NSRect(origin: .zero, size: Self.whole)
        board = Piece(look, size)
        tilt = Piece(look, size)
        ground = Piece(look, Self.pane, fill: BarTheme.paneFill, radius: Self.paneRadius)
        footer = Piece(look, NSRect(x: Self.pane.minX, y: Self.foot, width: Self.pane.width, height: Grid.margin))
        plate = Piece(look, .zero, fill: BarTheme.faceFill, radius: BarTheme.capRadius, clips: true)
        words = Piece(look)
        mark = Piece(look, NSRect(x: 0, y: 0, width: Self.star, height: Self.star))
        caps = Self.caps(starOnLeft: starOnLeft, look: look)
        tilt.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        tilt.position = CGPoint(x: size.midX, y: size.midY)
        board.addSublayer(tilt)
        tilt.addSublayer(ground)
        tilt.addSublayer(footer)
        assemble()
    }

    private static func caps(starOnLeft: Bool, look: Piece.Look) -> [String: Cap] {
        var caps: [String: Cap] = [:]
        for (index, row) in rows(starOnLeft: starOnLeft).enumerated() {
            var x = start.x
            for (name, units) in row {
                let width = (unit * units + gap * (units - 1)).rounded()
                let home = NSRect(x: x, y: start.y + CGFloat(index) * Self.row, width: width, height: unit)
                caps[name] = Cap(name: name, legend: legends[name] ?? name, low: lowKeys.contains(name), home: home, look: look)
                x += width + gap
            }
        }
        return caps
    }

    private func assemble() {
        for cap in caps.values.sorted(by: { $0.home.minX < $1.home.minX }) {
            cap.lift = Spring(reel, [0, 1]) { [weak self, weak cap] _ in cap.map { self?.stand($0) } }
            cap.place = Spring(reel, [cap.home.minX, cap.home.minY, 1]) { [weak self, weak cap] _ in cap.map { self?.put($0) } }
            tilt.addSublayer(cap.holder)
        }
        for name in [starOnLeft ? "star" : "command", "star"] {
            tilt.addSublayer(cap(name).holder)
        }
        cap("space").holder.insertSublayer(plate, above: cap("space").side)
        plate.addSublayer(words)
        cap("star").holder.addSublayer(mark)
        lean = Spring(reel, [0, 0]) { [weak self] in self?.lean($0) }
        width = Spring(reel, [1]) { [weak self] _ in self?.widen() }
        widen()
        floor = Spring(reel, [Self.pane.height]) { [weak self] in
            self?.ground.place(NSRect(origin: Self.pane.origin, size: NSSize(width: Self.pane.width, height: $0[0])))
        }
        for name in ["star", "space"] {
            cap(name).state = .up
        }
        for cap in caps.values {
            cap.lift.put([rise(cap), 1])
            paint(cap)
        }
    }

    func cap(_ name: String) -> Cap {
        caps[name]!
    }

    private func put(_ cap: Cap) {
        guard let place = cap.place else { return }
        cap.holder.position = CGPoint(x: place.at[0] + slide(cap), y: place.at[1])
        cap.holder.scale(place.at[2])
    }

    private func slide(_ cap: Cap) -> CGFloat {
        guard let width, ["fn", "control", "option", starOnLeft ? "star" : "command"].contains(cap.name) else { return 0 }
        return (Self.start.x - cap.home.minX) * width.at[0]
    }

    private func stand(_ cap: Cap) {
        guard let lift = cap.lift else { return }
        let rise = lift.at[0], scale = lift.at[1], size = cap.home.size
        cap.face.position = CGPoint(x: size.width * (1 - scale) / 2, y: size.height * (1 - scale) / 2 - rise)
        cap.face.scale(scale)
        cap.side.isHidden = cap.state == .sunk && rise <= 0
        cap.side.place(NSRect(x: 0, y: -rise, width: size.width, height: size.height + max(0, rise)))
        if cap.name == "star" {
            mark.position = CGPoint(x: (size.width - Self.star) / 2, y: (size.height - Self.star) / 2 - rise)
        }
        if cap.name == "space" {
            spread()
        }
    }

    private func widen() {
        for name in ["fn", "control", "option", starOnLeft ? "star" : "command"] {
            put(cap(name))
        }
        spread()
    }

    private func spread() {
        guard let width else { return }
        let space = cap("space"), rise = space.lift.at[0]
        let from = (Self.wideFrom - space.home.minX) * width.at[0]
        let box = NSRect(x: from, y: -rise, width: space.home.width - from, height: space.home.height)
        plate.place(box)
        space.side.place(NSRect(origin: box.origin, size: NSSize(width: box.width, height: box.height + max(0, rise))))
        let closed = width.to[0] == 0 && abs(width.at[0]) < Self.shut
        plate.isHidden = closed
        space.face.isHidden = !closed
    }

    private static let shut: CGFloat = 0.01

    private func lean(_ turn: [CGFloat]) {
        var view = CATransform3DIdentity
        view.m34 = -1 / Self.eye
        view = CATransform3DRotate(view, turn[0] * .pi / 180, 1, 0, 0)
        tilt.transform = CATransform3DRotate(view, turn[1] * .pi / 180, 0, 1, 0)
    }

    private func rise(_ cap: Cap) -> CGFloat {
        if cap.held {
            return cap.state == .sunk ? 0 : Ceramic.Side.pressed
        }
        return cap.waving ? Self.crest : cap.state == .sunk ? 0 : Self.rise
    }

    private static let crest: CGFloat = 15
    private static let squeeze: CGFloat = 0.965
    private static let press = Spring.Pull(900, 50)
    private static let release = Spring.Pull(420, 24)

    private func settle(_ cap: Cap) {
        cap.lift.go([rise(cap), cap.held && cap.state == .sunk ? Self.squeeze : 1], cap.held ? Self.press : Self.release)
    }

    private func set(_ cap: Cap, _ state: State) {
        guard cap.state != state, cap.name != "arrows" else { return }
        cap.state = state
        paint(cap)
        settle(cap)
    }

    func centre(_ name: String) -> CGPoint {
        let cap = cap(name)
        return CGPoint(x: cap.home.midX + slide(cap), y: cap.home.midY)
    }

    func face(_ name: String) -> NSRect {
        cap(name).home.offsetBy(dx: slide(cap(name)), dy: -Self.rise)
    }

    private func distance(_ first: String, _ second: String) -> CGFloat {
        let a = centre(first), b = centre(second)
        return hypot(a.x - b.x, a.y - b.y)
    }
}

extension FilmKeyboard {
    private static let icon: CGFloat = 32
    private static let line: CGFloat = 19
    private static let lap: CGFloat = 0.42
    private static let ring: CGFloat = 2.5
    private static let inset = NSPoint(x: Grid.close + Grid.hair, y: Grid.half)

    private func paint(_ cap: Cap) {
        let lit = cap.state == .lit || cap.waving
        cap.side.fill = lit ? BarTheme.litSideFill : BarTheme.sideFill
        cap.face.draw(grain: grain(for: cap)) { canvas in
            let box = canvas.bounds
            guard cap.name != "arrows" else {
                Self.arrows(on: canvas)
                return
            }
            let raised = cap.state != .sunk || cap.waving
            if raised {
                canvas.slab(box, lit && cap.name != "star" ? .lit : .key, side: 0)
            } else {
                canvas.well(box)
            }
            if lit, cap.name == "star" {
                canvas.ring(box, BarTheme.accent, width: Self.ring, radius: BarTheme.capRadius)
            }
            let ink = lit ? BarTheme.onAccent : BarTheme.ink
            canvas.line(cap.legend, at: NSPoint(x: Self.inset.x, y: cap.low && cap.label.lines.isEmpty ? box.maxY - Self.inset.y - Self.line : Self.inset.y),
                        role: raised ? .emphasis : .body, color: lit ? BarTheme.onAccent : BarTheme.secondaryColor)
            guard raised, cap.state != .lit || !cap.isPlain else { return }
            for (index, line) in cap.label.lines.reversed().enumerated() {
                let y = box.maxY - Self.inset.y - Self.line * CGFloat(index + 1)
                canvas.name(line.text, at: NSPoint(x: Self.inset.x, y: y), room: box.width - Self.inset.x - Grid.tight, role: .emphasis,
                            color: line.quiet && !lit ? BarTheme.secondaryColor : ink, orSmaller: .heading)
            }
            for (index, icon) in cap.label.icons.enumerated().reversed() {
                let back = CGFloat(cap.label.icons.count - 1 - index) * (Self.icon * Self.lap).rounded()
                canvas.picture(icon, in: NSRect(x: box.maxX - Self.inset.y - Self.icon - back, y: Self.inset.y, width: Self.icon,
                                                height: Self.icon))
            }
        }
    }

    private static func arrows(on canvas: Canvas) {
        let height = (canvas.bounds.height - Grid.tight) / 2
        for (index, legend) in ["↑", "↓"].enumerated() {
            let box = NSRect(x: 0, y: CGFloat(index) * (height + Grid.tight), width: canvas.bounds.width, height: height)
            canvas.well(box, radius: BarTheme.controlRadius)
            canvas.words(legend, in: box, role: .body, color: BarTheme.secondaryColor, align: .centre, centred: true)
        }
    }

    private func grain(for cap: Cap) -> CGFloat {
        look.grain * (cap.home.minY > Self.start.y + Self.row * 2 ? closeGrain : min(closeGrain, 2))
    }

    func sharpen(_ zoom: CGFloat) {
        closeGrain = max(1, zoom)
        for cap in caps.values {
            cap.face.sharpen(grain(for: cap))
        }
    }

    func drawMark(_ turn: (x: Double, y: Double, z: Double), zoom: CGFloat, color: NSColor = BarTheme.accent) {
        let faces = Mark.faces(turn: turn)
        mark.draw(grain: look.grain * max(1, zoom)) {
            $0.star(centre: NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), size: $0.bounds.width, faces: faces, color: color)
        }
    }
}

extension FilmKeyboard {
    private static let far: CGFloat = 900
    private static let waveSpeed: TimeInterval = 0.00085
    private static let waveTurn: TimeInterval = 0.19
    private static let waveFall: TimeInterval = 0.33
    private static let nudgeFirst: TimeInterval = 1.6
    private static let nudgeEvery: TimeInterval = 2.4
    private static let nudgeAgain: TimeInterval = 0.17

    func teach(_ name: String, _ label: Label) {
        learned.insert(name)
        cap(name).label = label
        if cap(name).state == .up {
            paint(cap(name))
        } else {
            set(cap(name), .up)
        }
    }

    func forget(_ name: String) {
        learned.remove(name)
        cap(name).label = Label()
        set(cap(name), .sunk)
    }

    func relabel(to labels: [String: Label]) {
        caps.keys.forEach { relabel($0, to: labels[$0]) }
    }

    func relabel(_ name: String, to label: Label?) {
        guard name != "star", name != "arrows" else { return }
        if let label {
            teach(name, label)
        } else {
            forget(name)
        }
    }

    func light(_ names: [String], named: Bool = false) {
        guard names != lit else { return }
        for name in lit where !names.contains(name) {
            set(cap(name), learned.contains(name) ? .up : .sunk)
        }
        lit = names
        nudge = reel.time + Self.nudgeFirst
        for name in names {
            cap(name).isPlain = !named
            set(cap(name), .lit)
        }
    }

    func beat() {
        guard !lit.isEmpty, !reel.calm, reel.time >= nudge else { return }
        nudge = reel.time + Self.nudgeEvery
        dip()
        reel.after(Self.nudgeAgain, passing: true) { [weak self] in self?.dip() }
    }

    private func dip() {
        for name in lit where !cap(name).held {
            cap(name).lift.kick([-120, 0], Self.release)
        }
    }

    func hold(_ name: String, _ held: Bool) {
        guard let cap = caps[name], cap.held != held else { return }
        cap.held = held
        settle(cap)
        if held {
            push(name)
        }
    }

    func tap(_ name: String) {
        hold(name, true)
        reel.after(0.17) { [weak self] in self?.hold(name, false) }
    }

    func push(_ name: String) {
        let at = centre(name)
        lean.kick([-(at.y - Self.whole.height / 2) / 9, (at.x - Self.whole.width / 2) / 34], Spring.Pull(260, 17))
    }

    func wave(_ turned: @escaping (String) -> Void) {
        guard !reel.calm else {
            caps.keys.forEach(turned)
            return
        }
        for cap in caps.values {
            guard cap.isWaved else {
                turned(cap.name)
                continue
            }
            reel.after(TimeInterval(distance(cap.name, "star")) * Self.waveSpeed) { [weak self] in
                guard let self else { return }
                cap.waving = true
                paint(cap)
                cap.lift.go([Self.crest, 1], Spring.Pull(320, 26))
                reel.after(Self.waveTurn) { turned(cap.name) }
                reel.after(Self.waveFall) { [weak self] in
                    cap.waving = false
                    self?.paint(cap)
                    self?.settle(cap)
                }
            }
        }
    }

    func narrow() {
        width.go([0], Spring.Pull(120, 19))
    }

    func showFooter(_ paint: @escaping (Canvas) -> Void) {
        floor.go([Self.footed.height], Spring.Pull(170, 22))
        footer.draw(paint)
    }

    func gather() {
        footer.isHidden = true
        let star = centre("star")
        for cap in caps.values where cap.name != "star" {
            let delay = TimeInterval(Self.far - min(Self.far, distance(cap.name, "star"))) * 0.00042
            reel.after(reel.calm ? 0 : delay) {
                cap.place.go([star.x, star.y, 0], Spring.Pull(200, 30))
            }
        }
    }

    var paneFrame: NSRect {
        ground.frame
    }

    func clearPane() {
        ground.isHidden = true
        for cap in caps.values {
            cap.holder.isHidden = true
        }
    }
}
