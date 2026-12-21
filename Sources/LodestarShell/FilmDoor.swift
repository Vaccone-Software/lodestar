import AppKit
import LodestarCore

class FilmDoor {
    typealias Label = FilmKeyboard.Label

    unowned let film: OpeningFilm
    let name: String
    let key: String
    var typed = ""
    private var pill: FilmPill?
    private var found: [Piece] = []

    init(film: OpeningFilm, name: String, key: String) {
        self.film = film
        self.name = name
        self.key = key
    }

    static func make(_ opening: Opening, film: OpeningFilm) -> FilmDoor? {
        switch opening {
        case .lodestar: nil
        case .click: ClickDoor(film: film)
        case .scroll: ScrollDoor(film: film)
        case .keep: KeepDoor(film: film)
        case .select: SelectDoor(film: film)
        case .layouts: LayoutsDoor(film: film)
        }
    }

    var opensWith: [String] {
        ["star", key]
    }

    var labels: [String: Label] {
        [:]
    }

    func open(_: Opening.Beat) {}
    func play(_: Opening.Beat) {}
    func wrote() {}
    func beat() {}

    func show(_ run: OpeningRun) {
        guard run.scene.steps.contains(where: \.isTyped), run.typed != typed, !run.typed.isEmpty || !run.done else { return }
        type(run.typed)
    }

    func emptyPill() {
        pill?.write("")
    }

    func type(_ text: String) {
        guard text != typed else { return }
        typed = text
        pill?.write(text)
        wrote()
    }

    func arrive(_ windows: [(window: FilmWindow, box: NSRect)], zoom: CGFloat = 1, then: @escaping () -> Void) {
        let reel = film.reel
        for (window, box) in windows {
            window.box.put(FilmWindow.values(box.offsetBy(dx: 0, dy: -Self.above), OpeningFilm.windowCorner, zoom))
            film.below.addSublayer(window.sheet)
        }
        film.keys.teach(key, .name(name))
        reel.after(reel.calm ? 0 : 0.1) { [film] in
            film.dock()
            for (window, box) in windows {
                window.box.go(FilmWindow.values(box, OpeningFilm.windowCorner, zoom), Spring.Pull(90, 16))
            }
        }
        reel.after(reel.calm ? 0 : 0.62) { [film, opensWith] in opensWith.forEach(film.keys.tap) }
        reel.after(reel.calm ? 0 : 0.74, then)
    }

    private static let above: CGFloat = 640
    static let bud: CGFloat = 0.3

    func raisePill(_ glyph: Glyph) {
        pill = FilmPill(film, glyph: glyph, from: "/")
    }

    func dropPill() {
        pill?.leave(to: "/")
        pill = nil
    }

    func underline(_ box: NSRect) {
        let piece = Piece(film.look, box, fill: BarTheme.accent, radius: box.height / 2)
        film.above.addSublayer(piece)
        found.append(piece)
    }

    func clearFound() {
        found.forEach { $0.removeFromSuperlayer() }
        found = []
        film.clearTags()
    }

    func returnTag(before point: CGPoint) {
        film.stampTag("⏎", from: "return", to: CGPoint(x: point.x - OpeningFilm.tag.width - Grid.close, y: point.y), lit: true)
    }

    func fold() {
        clearFound()
        dropPill()
    }

    static func plain(_ names: String) -> [String: Label] {
        Dictionary(uniqueKeysWithValues: names.map { (String($0), Label()) })
    }

    static func name(_ lines: String...) -> Label {
        Label(lines: lines.map { StarMapView.Line(text: $0) })
    }
}

extension Opening.Step {
    var isTyped: Bool {
        guard case .type = self else { return false }
        return true
    }
}

final class FilmPill {
    private static let height: CGFloat = 52
    private static let glyph: CGFloat = 24
    private static let least: CGFloat = 128
    private static let foot: CGFloat = 480
    private static let bar = NSSize(width: 2, height: 26)

    private let film: OpeningFilm
    private let window: FilmWindow
    private let words: Piece
    private let caret: Piece

    init(_ film: OpeningFilm, glyph: Glyph, from key: String) {
        self.film = film
        window = FilmWindow(film.look, reel: film.reel, from: film.spot(key), corner: film.keyCorner,
                            size: NSSize(width: Self.least, height: Self.height), fill: BarTheme.paneFill)
        words = Piece(film.look, NSRect(x: Self.start, y: 0, width: OpeningFilm.cardWidth, height: Self.height))
        caret = Piece(film.look, NSRect(x: Self.start, y: (Self.height - Self.bar.height) / 2, width: Self.bar.width, height: Self.bar.height),
                      fill: BarTheme.accent)
        let image = NSImage.glyph(glyph, size: Self.glyph)
        window.content.addSublayer(words)
        window.content.addSublayer(caret)
        let mark = Piece(film.look, NSRect(x: Grid.section, y: 0, width: Self.height, height: Self.height))
        mark.draw { $0.picture(image, in: NSRect(x: 0, y: (Self.height - image.size.height) / 2, width: image.size.width, height: image.size.height)) }
        window.content.addSublayer(mark)
        film.above.addSublayer(window.sheet)
        write("")
    }

    private static let start = Grid.section + glyph + Grid.group

    func write(_ text: String) {
        let room = text.isEmpty ? 0 : BarTheme.width(of: text, in: .field, night: film.look.isNight)
        words.draw { $0.words(text, in: $0.bounds, role: .field, centred: true) }
        caret.position.x = Self.start + room + Grid.hair
        let width = max(Self.least, Self.start + room + Grid.margin)
        let box = NSRect(x: (OpeningFilm.whole.width - width) / 2, y: Self.foot - Self.height, width: width, height: Self.height)
        window.box.go(FilmWindow.values(box, Self.height / 2), Spring.Pull(230, 26))
    }

    func leave(to key: String) {
        film.home(window, to: key)
    }
}
