import AppKit

final class FilmWindow {
    let sheet: Piece
    let content: Piece
    private let clip: Piece
    private let casting = PaneShadow(flipped: true)
    private let whole: CGFloat
    private(set) var box: Spring!

    init(_ look: Piece.Look, reel: Reel, from: NSRect, corner: CGFloat, size: NSSize, fill: NSColor) {
        whole = size.width
        sheet = Piece(look, from, fill: fill)
        clip = Piece(look, clips: true)
        content = Piece(look, NSRect(origin: .zero, size: size))
        sheet.addSublayer(casting.layer)
        sheet.addSublayer(clip)
        clip.addSublayer(content)
        sheet.borderWidth = Ceramic.Edge.line
        let paint = { [casting, weak sheet] in
            guard let view = look.view else { return }
            casting.paint(in: view, under: Ceramic.resolved(fill, in: view))
            sheet?.borderColor = Ceramic.resolved(BarTheme.hairline, in: view)
        }
        sheet.onAppearance = paint
        paint()
        box = Spring(reel, Self.values(from, corner, from.width / size.width)) { [weak self] in self?.place($0) }
    }

    static func values(_ rect: NSRect, _ corner: CGFloat, _ scale: CGFloat = 1) -> [CGFloat] {
        [rect.minX, rect.minY, rect.width, rect.height, corner, scale]
    }

    var frame: NSRect {
        sheet.frame
    }

    func shrink(to rect: NSRect, corner: CGFloat) {
        box.go(Self.values(rect, corner, rect.width / whole), Spring.Pull(230, 30))
    }

    private func place(_ at: [CGFloat]) {
        let box = Spring.box(at), size = box.size
        let corner = min(max(0, at[4]), min(size.width, size.height) / 2)
        sheet.place(box)
        sheet.cornerRadius = corner
        casting.cast(outline: NSRect(origin: .zero, size: size), radius: corner)
        clip.place(NSRect(origin: .zero, size: size))
        clip.cornerRadius = corner
        content.scale(max(0, at[5]))
    }
}

final class FilmStamp {
    let piece: Piece
    private(set) var at: Spring!

    init(_ look: Piece.Look, reel: Reel, size: NSSize, centre: CGPoint, scale: CGFloat, grain: CGFloat? = nil, paint: @escaping (Canvas) -> Void) {
        piece = Piece(look, NSRect(origin: .zero, size: size))
        piece.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        piece.draw(grain: grain, paint)
        at = Spring(reel, [centre.x, centre.y, scale]) { [weak piece] in
            piece?.position = CGPoint(x: $0[0], y: $0[1])
            piece?.scale(max(0, $0[2]))
        }
    }

    func go(_ centre: CGPoint, _ scale: CGFloat = 1, _ pull: Spring.Pull = .firm) {
        at.go([centre.x, centre.y, scale], pull)
    }

    func leave() {
        at.go([at.to[0], at.to[1], 0], Spring.Pull(400, 40))
    }
}

final class FilmMail {
    static let size = NSSize(width: 1290, height: 494)
    static let list: CGFloat = 330
    static let row: CGFloat = 70
    static let listTop: CGFloat = 54
    private static let face: CGFloat = 36
    private static let faceSide: CGFloat = 12
    static let edge: CGFloat = 48
    static let top: CGFloat = 52
    static let rule: CGFloat = 116
    private static let sendTop: CGFloat = 56
    private static let sendSide: CGFloat = 44
    static let send = NSSize(width: 86, height: 38)
    static let lineTop: CGFloat = 138
    static let leading: CGFloat = 40
    static let lineHeight: CGFloat = 30
    private static let caret = NSSize(width: 2, height: 26)
    static let under: CGFloat = 3
    private static let blink: TimeInterval = 1.1
    static let people = [("Ana Moreno", "Dinner on Friday"), ("Harbor House", "Your table for four"), ("Sam Okafor", "Photos from Sunday"),
                         ("City Library", "A book is due"), ("Trains", "Your seat, 14A"), ("Mum", "Call me when you can")]
    private static let before = "Hi Ana, I’m ", wrong = "realy", missing = "l", right = "really", after = " glad you can come."

    let window: FilmWindow
    private let look: Piece.Look
    private let reel: Reel
    private let sidebar: Piece
    private let main: Piece
    private let button: Piece
    private let caret: Piece
    private let line: Piece
    private let mark: Piece
    private var slim: Spring!
    private var rule: Spring!
    private var gone: Spring!
    private var width = FilmMail.size.width
    private var row = 0
    private let spellsWell: Bool

    init(_ look: Piece.Look, reel: Reel, from: NSRect, corner: CGFloat, spellsWell: Bool) {
        self.look = look
        self.reel = reel
        self.spellsWell = spellsWell
        window = FilmWindow(look, reel: reel, from: from, corner: corner, size: Self.size, fill: BarTheme.desk(\.window))
        sidebar = Piece(look, NSRect(x: 0, y: 0, width: Self.list, height: Self.size.height))
        main = Piece(look, NSRect(x: Self.list, y: 0, width: Self.size.width - Self.list, height: Self.size.height))
        button = Piece(look, NSRect(origin: .zero, size: Self.send))
        caret = Piece(look, NSRect(origin: .zero, size: Self.caret), fill: BarTheme.desk(\.button))
        line = Piece(look, NSRect(x: Self.edge, y: Self.lineTop, width: Self.size.width - Self.list - Self.edge * 2, height: Self.lineHeight))
        mark = Piece(look, fill: BarTheme.accent, radius: Self.under / 2)
        for piece in [main, sidebar] {
            window.content.addSublayer(piece)
        }
        for piece in [line, mark, button, caret] {
            main.addSublayer(piece)
        }
        window.content.addSublayer(FilmLights.piece(look))
        sidebar.draw { Self.sidebar(on: $0) }
        main.draw { canvas in
            canvas.line("Dinner on Friday", at: NSPoint(x: Self.edge, y: Self.top), role: .largeFigure, color: BarTheme.desk(\.ink))
            canvas.line("To Ana Moreno", at: NSPoint(x: Self.edge, y: Self.top + Self.lineHeight + Grid.tight), color: BarTheme.desk(\.quietInk))
            canvas.fill(NSRect(x: Self.edge, y: Self.rule, width: canvas.bounds.width, height: 1), BarTheme.desk(\.line))
        }
        press(false)
        write(spellsWell ? Self.right : Self.wrong)
        slim = Spring(reel, [0]) { [weak self] in
            self?.sidebar.position = CGPoint(x: -Self.list * $0[0], y: 0)
            self?.arrange()
        }
        gone = Spring(reel, [0]) { [weak self] _ in self?.arrange() }
        rule = Spring(reel, [0]) { [weak self] in self?.underline($0[0]) }
        window.box.onMove = { [weak self, place = window.box.onMove] in
            place($0)
            self?.width = $0[2] / max($0[5], .ulpOfOne)
            self?.arrange()
        }
        putCaret(after: Self.before + (spellsWell ? Self.right : Self.wrong) + Self.after, on: 0)
    }

    private static func sidebar(on canvas: Canvas) {
        canvas.fill(canvas.bounds, BarTheme.desk(\.sidebar))
        canvas.fill(NSRect(x: canvas.bounds.maxX - 1, y: 0, width: 1, height: canvas.bounds.height), BarTheme.desk(\.line))
        for (index, person) in people.enumerated() {
            Self.person(person, in: NSRect(x: Grid.close, y: listTop + CGFloat(index) * row, width: canvas.bounds.width - Grid.group, height: row),
                        chosen: index == 0, on: canvas)
        }
    }

    static let textSide: CGFloat = 62

    static func person(_ person: (String, String), in box: NSRect, chosen: Bool, on canvas: Canvas) {
        if chosen {
            canvas.fill(box, BarTheme.desk(\.chosen), radius: BarTheme.controlRadius)
        }
        let round = NSRect(x: box.minX + faceSide, y: box.midY - face / 2, width: face, height: face)
        canvas.fill(round, BarTheme.desk(chosen ? \.window : \.chosen), radius: face / 2)
        canvas.words(String(person.0.prefix(1)), in: round, role: .emphasis, color: BarTheme.desk(\.quietInk), align: .centre, centred: true)
        canvas.line(person.0, at: NSPoint(x: box.minX + textSide, y: box.minY + Grid.part), role: .emphasis, color: BarTheme.desk(\.ink))
        canvas.line(person.1, at: NSPoint(x: box.minX + textSide, y: box.midY + Grid.hair), color: BarTheme.desk(\.quietInk))
    }

    private func arrange() {
        guard let slim, let gone else { return }
        main.position = CGPoint(x: Self.list * (1 - slim.at[0]), y: -Self.size.height * gone.at[0])
        button.position = CGPoint(x: width - main.position.x - Self.sendSide - Self.send.width, y: Self.sendTop)
    }

    func squeeze(_ on: Bool) {
        slim.go([on ? 1 : 0], Spring.Pull(130, 20))
    }

    func press(_ pressed: Bool) {
        button.draw { canvas in
            canvas.fill(canvas.bounds, BarTheme.desk(pressed ? \.buttonPressed : \.button), radius: BarTheme.controlRadius)
            canvas.words("Send", in: canvas.bounds, role: .emphasis, color: BarTheme.desk(\.buttonInk), align: .centre, centred: true)
        }
    }

    func send() {
        gone.go([1], Spring.Pull(90, 19))
    }

    private func wide(_ text: String) -> CGFloat {
        BarTheme.width(of: text, in: .field, night: look.isNight)
    }

    private func write(_ word: String, lit: Bool = false) {
        line.draw { canvas in
            canvas.line(Self.before + word + Self.after, at: .zero, role: .field, color: BarTheme.desk(\.ink))
            if lit {
                let from = BarTheme.width(of: Self.before, in: .field, night: BarTheme.isNight(canvas.effectiveAppearance))
                canvas.line(word, at: NSPoint(x: from, y: 0), role: .field, color: BarTheme.accent)
            }
        }
    }

    private func underline(_ share: CGFloat) {
        mark.place(NSRect(x: Self.edge + wide(Self.before), y: Self.lineTop + Self.lineHeight, width: wide(Self.wrong) * share, height: Self.under))
    }

    func doubt() {
        rule.go([1], Spring.Pull(160, 24))
    }

    func mend() {
        rule.go([0], Spring.Pull(260, 30))
        write(Self.right, lit: true)
        reel.after(0.55) { [weak self] in self?.write(Self.right) }
    }

    private func putCaret(after text: String, on row: Int) {
        self.row = row
        caret.position = CGPoint(x: Self.edge + wide(text) + Grid.hair, y: Self.lineTop + CGFloat(row) * Self.leading + Grid.hair)
    }

    func newLine() {
        putCaret(after: "", on: row + 1)
    }

    func add(_ text: String) {
        let piece = Piece(look, NSRect(x: Self.edge, y: Self.lineTop + CGFloat(row) * Self.leading, width: wide(text) + Grid.close,
                                       height: Self.lineHeight))
        piece.draw { $0.line(text, at: .zero, role: .field, color: BarTheme.desk(\.ink)) }
        main.insertSublayer(piece, below: caret)
        putCaret(after: text, on: row)
    }

    func beat() {
        caret.isHidden = !reel.calm && reel.time.truncatingRemainder(dividingBy: Self.blink) > Self.blink / 2
    }

    private func spot(_ point: CGPoint) -> CGPoint {
        CGPoint(x: window.box.to[0] + point.x, y: window.box.to[1] + point.y)
    }

    var wordSpot: CGPoint {
        spot(CGPoint(x: Self.list + Self.edge + wide(Self.before) + wide(Self.wrong) / 2, y: Self.lineTop))
    }

    var sendSpot: CGPoint {
        spot(CGPoint(x: Spring.box(window.box.to).width - Self.sendSide - Self.send.width, y: Self.sendTop))
    }

    var lineSpot: CGPoint {
        spot(CGPoint(x: (slim.to[0] > 0 ? 0 : Self.list) + Self.edge, y: Self.lineTop + CGFloat(row) * Self.leading))
    }

    func rowSpot(_ index: Int) -> CGPoint {
        spot(CGPoint(x: Grid.section, y: Self.listTop + Self.row * CGFloat(index) + Grid.group))
    }
}

enum FilmLights {
    private static let size: CGFloat = 13
    private static let start = NSPoint(x: 20, y: 20)
    private static let step: CGFloat = 21
    private static let whole = NSSize(width: 63, height: 13)

    static func piece(_ look: Piece.Look) -> Piece {
        let piece = Piece(look, NSRect(origin: start, size: whole))
        piece.draw { canvas in
            for index in 0 ..< 3 {
                canvas.fill(NSRect(x: CGFloat(index) * step, y: 0, width: size, height: size), BarTheme.desk { $0.lights[index] }, radius: size / 2)
            }
        }
        return piece
    }
}

enum FilmNotes {
    static let size = NSSize(width: 478, height: 494)
    private static let edge: CGFloat = 34
    private static let top: CGFloat = 52
    private static let first: CGFloat = 104
    private static let leading: CGFloat = 40
    private static let ring: CGFloat = 19

    static func window(_ look: Piece.Look, reel: Reel, from: NSRect, corner: CGFloat) -> FilmWindow {
        let window = FilmWindow(look, reel: reel, from: from, corner: corner, size: size, fill: BarTheme.desk(\.window))
        window.content.draw { canvas in
            canvas.line("To bring", at: NSPoint(x: edge, y: top), role: .largeFigure, color: BarTheme.desk(\.ink))
            for (index, thing) in ["Wine", "Candles", "The good knives", "Ice"].enumerated() {
                let y = first + CGFloat(index) * leading
                canvas.outline(NSRect(x: edge, y: y + Grid.hair, width: ring, height: ring), radius: ring / 2, color: BarTheme.desk(\.quietInk))
                canvas.line(thing, at: NSPoint(x: edge + Grid.margin, y: y), role: .title, color: BarTheme.desk(\.ink))
            }
        }
        window.content.addSublayer(FilmLights.piece(look))
        return window
    }
}

final class FilmDraft {
    static let size = NSSize(width: 860, height: 138)
    private static let edge: CGFloat = 32
    private static let top: CGFloat = 28
    private static let line: CGFloat = 32
    private static let icon: CGFloat = 26
    private static let below: CGFloat = 20
    private static let meter: CGFloat = 4
    private static let bar = NSSize(width: 3, height: 26)

    let window: FilmWindow
    private let look: Piece.Look
    private let reel: Reel
    private let heard: Piece
    private let caret: Piece
    private let light: Piece
    private var level: CGFloat = 0
    private var said: [String] = []
    private var sure = 0
    var listens = false

    init(_ look: Piece.Look, reel: Reel, from: NSRect, corner: CGFloat, icon: NSImage?) {
        self.look = look
        self.reel = reel
        window = FilmWindow(look, reel: reel, from: from, corner: corner, size: Self.size, fill: BarTheme.paneFill)
        heard = Piece(look, NSRect(x: Self.edge, y: Self.top, width: Self.size.width - Self.edge * 2, height: Self.line))
        caret = Piece(look, NSRect(origin: NSPoint(x: Self.edge, y: Self.top), size: Self.bar), fill: BarTheme.accent, radius: Self.bar.width / 2)
        light = Piece(look, fill: BarTheme.accent, radius: Self.meter / 2)
        window.content.draw { canvas in
            let row = NSRect(x: Self.edge, y: canvas.bounds.maxY - Self.below - Self.icon, width: canvas.bounds.width - Self.edge * 2,
                             height: Self.icon)
            icon.map { canvas.picture($0, in: NSRect(origin: row.origin, size: NSSize(width: Self.icon, height: Self.icon))) }
            canvas.words("Mail", in: row.offsetBy(dx: Self.icon + Grid.part, dy: 0), role: .title, centred: true)
            canvas.words("Built-in Microphone", in: row, role: .body, color: BarTheme.secondaryColor, align: .right, centred: true)
        }
        for piece in [heard, caret, light] {
            window.content.addSublayer(piece)
        }
    }

    var text: String {
        said.joined(separator: " ")
    }

    var textSpot: CGPoint {
        CGPoint(x: window.box.to[0] + Self.edge, y: window.box.to[1] + Self.top)
    }

    func hear(_ word: String) {
        said.append(word)
        write()
        let count = said.count
        reel.after(0.43) { [weak self] in
            self?.sure = count
            self?.write()
        }
    }

    func empty() {
        heard.isHidden = true
        caret.isHidden = true
    }

    private func write() {
        let whole = text, known = said.prefix(sure).joined(separator: " ")
        heard.draw { canvas in
            canvas.line(whole, at: .zero, role: .field, color: BarTheme.secondaryColor)
            let room = BarTheme.width(of: known, in: .field, night: BarTheme.isNight(canvas.effectiveAppearance))
            canvas.fill(NSRect(x: 0, y: 0, width: room, height: canvas.bounds.height), BarTheme.paneFill)
            canvas.line(known, at: .zero, role: .field)
        }
        caret.position = CGPoint(x: Self.edge + BarTheme.width(of: whole, in: .field, night: look.isNight) + Grid.tight, y: Self.top)
    }

    func beat() {
        let t = reel.time
        let voice = 0.42 + 0.26 * abs(sin(t / 0.17) * sin(t / 0.41 + 1)) + 0.16 * abs(sin(t / 0.097))
        level += ((listens ? (reel.calm ? 1 : voice) : 0) - level) * 0.18
        let width = Self.size.width * level
        light.place(NSRect(x: (Self.size.width - width) / 2, y: 0, width: width, height: Self.meter))
    }
}
