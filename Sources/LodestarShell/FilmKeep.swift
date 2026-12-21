import AppKit
import LodestarCore

final class KeepDoor: FilmDoor {
    private let mail: FilmMail
    private var options: FilmStamp?
    private var page: FilmBooking?
    private static let menuSize = NSSize(width: 250, height: 176)
    private static let choice: CGFloat = 40
    private static let menuFoot: CGFloat = 316
    private static let choices: [(Glyph, String, String)] = [(.pin, "Keep", "K"), (.edit, "Edit", "E"), (.delete, "Delete", "D"),
                                                             (.neverSave, "Never save", "X")]

    init(film: OpeningFilm) {
        mail = FilmMail(film.look, reel: film.reel, from: NSRect(origin: .zero, size: OpeningFilm.full.size), corner: OpeningFilm.windowCorner,
                        spellsWell: true)
        super.init(film: film, name: "Keep", key: "v")
    }

    override var opensWith: [String] {
        ["shift", "command", "v"]
    }

    override var labels: [String: Label] {
        Self.plain("asdfghkl;").merging([
            "j": Self.name("Newest"), "shift": Self.name("With formatting"), "control": Self.name("Convert"), "command": Self.name("Options"),
            "/": Self.name("Search"), "tab": Self.name("One app"), "=": Self.name("Bring"),
            "1": Self.name("Keepsake"), "2": Label(), "3": Label(), "4": Label(),
        ]) { $1 }
    }

    override func open(_ beat: Opening.Beat) {
        switch beat {
        case .newest:
            film.mail = mail
            arrive([(mail.window, OpeningFilm.full)]) { [film] in film.openCards() }
            film.lasts(1.35)
        case .options:
            film.openCards()
            film.lasts(0.7)
        case .seek:
            film.keys.teach("=", .name("Bring"))
        default: break
        }
    }

    override func play(_ beat: Opening.Beat) {
        switch beat {
        case .newest:
            film.paste()
            film.speak("Pasted.")
            film.lasts(1.2)
        case .options:
            openOptions()
            film.lasts(0.6)
        case .discard: discard()
        case .seek: seek()
        case .hunt:
            type("hx")
            film.lasts(0.6)
        case .bring: bring()
        default: break
        }
    }

    override func wrote() {
        clearFound()
        guard let page, !typed.isEmpty else { return }
        let box = page.word(first: typed.count)
        underline(box)
        if typed == "hx" {
            film.stampTag("⏎", from: "return", to: CGPoint(x: box.minX, y: box.minY - FilmBooking.over), lit: true)
        }
    }

    private func openOptions() {
        guard film.cards.count > 1 else { return }
        let size = Self.menuSize, at = film.cards[1].at.to[0]
        let made = FilmStamp(film.look, reel: film.reel, size: NSSize(width: size.width, height: size.height + Ceramic.Side.stage),
                             centre: CGPoint(x: at, y: Self.menuFoot), scale: Self.bud)
        { canvas in
            canvas.slab(NSRect(origin: .zero, size: size), .pane, radius: BarTheme.surfaceRadius, side: Ceramic.Side.stage)
            for (index, (glyph, word, letter)) in Self.choices.enumerated() {
                let row = NSRect(x: Grid.group, y: Grid.close + CGFloat(index) * Self.choice, width: size.width - Grid.margin, height: Self.choice)
                let image = NSImage.glyph(glyph, size: BarTheme.inputGlyph)
                canvas.picture(image, in: NSRect(x: row.minX, y: row.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
                canvas.words(word, in: row.offsetBy(dx: Grid.margin, dy: 0), role: .title, centred: true)
                let tag = OpeningFilm.tag
                canvas.legend(letter, in: NSRect(x: row.maxX - tag.width, y: row.midY - tag.height / 2 - Grid.hair, width: tag.width, height: tag.height),
                              lit: letter == "D")
            }
        }
        film.above.addSublayer(made.piece)
        made.go(CGPoint(x: at, y: Self.menuFoot - size.height / 2 - Grid.part), 1, .landing)
        options = made
    }

    private func discard() {
        options?.leave()
        options = nil
        guard film.cards.count > 1 else { return }
        let gone = film.cards.remove(at: 1)
        gone.go(CGPoint(x: gone.at.to[0], y: gone.at.to[1]), 0, .homeward)
        film.reel.after(0.4) { gone.piece.removeFromSuperlayer() }
        for index in film.cards.indices.dropFirst() {
            film.relabelCard(index, copy: index + 1)
            let card = film.cards[index]
            card.go(CGPoint(x: OpeningFilm.cardFrom + CGFloat(index) * OpeningFilm.cardStep, y: card.at.to[1]), 1, .dealt)
        }
        film.speak("Gone, and the rest close up.")
        film.lasts(1.5)
    }

    private func seek() {
        film.sweepCards()
        let made = FilmBooking(film.look, reel: film.reel, from: film.spot("="), corner: film.keyCorner)
        page = made
        film.below.addSublayer(made.window.sheet)
        made.window.box.go(FilmWindow.values(OpeningFilm.right, OpeningFilm.windowCorner), Spring.Pull(130, 19))
        mail.squeeze(true)
        mail.window.box.go(FilmWindow.values(OpeningFilm.left, OpeningFilm.windowCorner), Spring.Pull(130, 20))
        raisePill(.copied)
        film.lasts(0.7)
    }

    private func bring() {
        guard let page else { return }
        clearFound()
        dropPill()
        mail.newLine()
        film.fly(FilmBooking.code, from: page.codeSpot, role: .title, color: BarTheme.desk(\.ink)) { [mail] in mail.add(FilmBooking.code) }
        film.speak("Copied and pasted in one go.")
        film.lasts(1.8)
    }

    override func fold() {
        super.fold()
        film.mail = nil
        film.home(mail.window, to: key)
        page.map { film.home($0.window, to: "=") }
    }
}

final class FilmBooking {
    static let code = "HX4192"
    static let over: CGFloat = 62
    private static let before = "Booking "
    private static let edge: CGFloat = 34
    private static let top: CGFloat = 58
    private static let row: CGFloat = 176

    let window: FilmWindow
    private let look: Piece.Look

    init(_ look: Piece.Look, reel: Reel, from: NSRect, corner: CGFloat) {
        self.look = look
        window = FilmWindow(look, reel: reel, from: from, corner: corner, size: FilmNotes.size, fill: BarTheme.desk(\.window))
        window.content.draw { canvas in
            let ink = BarTheme.desk(\.ink)
            canvas.line("Harbor House", at: NSPoint(x: Self.edge, y: Self.top), role: .largeFigure, color: ink)
            canvas.line("Your table is booked", at: NSPoint(x: Self.edge, y: Self.top + FilmMail.lineHeight + Grid.tight), color: BarTheme.desk(\.quietInk))
            canvas.fill(NSRect(x: Self.edge, y: Self.row - Grid.margin, width: canvas.bounds.width, height: 1), BarTheme.desk(\.line))
            for (index, line) in [Self.before + Self.code, "Friday at eight", "Four people, by the window"].enumerated() {
                canvas.line(line, at: NSPoint(x: Self.edge, y: Self.row + CGFloat(index) * FilmMail.leading), role: .title, color: ink)
            }
        }
        window.content.addSublayer(FilmLights.piece(look))
    }

    var codeSpot: CGPoint {
        CGPoint(x: window.box.to[0] + Self.edge + BarTheme.width(of: Self.before, in: .title, night: look.isNight), y: window.box.to[1] + Self.row)
    }

    func word(first count: Int) -> NSRect {
        let at = codeSpot
        return NSRect(x: at.x, y: at.y + Grid.section, width: BarTheme.width(of: String(Self.code.prefix(count)), in: .title, night: look.isNight),
                      height: FilmMail.under)
    }
}
