import AppKit
import LodestarCore

final class ClickDoor: FilmDoor {
    private let inbox: FilmInbox
    private var menu: FilmStamp?
    private static let menuSize = NSSize(width: 232, height: 188)
    private static let choice: CGFloat = 42
    private static let choices = [("A", "Unread"), ("S", "Flagged"), ("D", "From people"), ("F", "With files")]

    init(film: OpeningFilm) {
        inbox = FilmInbox(film.look, reel: film.reel)
        super.init(film: film, name: "Click", key: ";")
    }

    override var labels: [String: Label] {
        Self.plain("asdfghjkl").merging([
            "shift": Self.name("Chain click"), "control": Self.name("Right", "click"), "command": Self.name("New tab"), "/": Self.name("Search"),
        ]) { $1 }
    }

    override func open(_ beat: Opening.Beat) {
        switch beat {
        case .letters:
            arrive([(inbox.window, OpeningFilm.full)]) { [weak self] in self?.letter(lit: "F") }
            film.lasts(1.2)
        case .chain:
            letter(lit: "S")
            film.lasts(0.4)
        case .search: film.keys.teach("/", .name("Search"))
        default: break
        }
    }

    override func play(_ beat: Opening.Beat) {
        switch beat {
        case .letters:
            film.clearTags()
            inbox.read(1)
            film.speak("It’s open.")
            film.lasts(1.15)
        case .chain:
            film.keys.teach("shift", .name("Chain click"))
            film.clearTags()
            openMenu()
            film.lasts(0.75)
        case .choose:
            film.clearTags()
            menu?.leave()
            menu = nil
            inbox.keep([0, 2, 5])
            film.speak("Only people now.")
            film.lasts(1.3)
        case .search:
            raisePill(.click)
            film.lasts(0.4)
        case .spell:
            type("photos")
            film.lasts(0.6)
        case .reach:
            fold()
            inbox.read(2)
            film.speak("That works for anything you can see.")
            film.lasts(1.6)
        default: break
        }
    }

    override func wrote() {
        clearFound()
        guard !typed.isEmpty else { return }
        let box = inbox.words(2, first: typed.count)
        underline(box)
        if typed == "photos" {
            returnTag(before: CGPoint(x: box.minX, y: box.minY - OpeningFilm.tag.height))
        }
    }

    private func letter(lit: String) {
        var spots = [("S", inbox.filterSpot), ("A", inbox.replySpot)]
        for (index, letter) in ["D", "F", "G", "H", "J", "K"].enumerated() {
            spots.append((letter, inbox.rowSpot(index)))
        }
        for (index, (letter, spot)) in spots.enumerated() {
            film.reel.after(Double(index) * 0.035) { [film] in film.stampTag(letter, from: ";", to: spot, lit: letter == lit) }
        }
    }

    private func openMenu() {
        let size = Self.menuSize, start = inbox.filterSpot
        let centre = CGPoint(x: start.x + size.width / 2, y: start.y + Grid.column + size.height / 2)
        let made = FilmStamp(film.look, reel: film.reel, size: NSSize(width: size.width, height: size.height + Ceramic.Side.large),
                             centre: CGPoint(x: centre.x, y: start.y + Grid.group), scale: Self.bud)
        { canvas in
            canvas.slab(NSRect(origin: .zero, size: size), .key, radius: BarTheme.surfaceRadius)
            for (index, choice) in Self.choices.enumerated() {
                let row = NSRect(x: OpeningFilm.tag.width + Grid.section, y: Grid.close + CGFloat(index) * Self.choice, width: size.width, height: Self.choice)
                canvas.words(choice.1, in: row, role: .title, centred: true)
            }
        }
        film.above.addSublayer(made.piece)
        made.go(centre, 1, .landing)
        menu = made
        for (index, choice) in Self.choices.enumerated() {
            let y = centre.y - size.height / 2 + Grid.part + CGFloat(index) * Self.choice
            film.reel.after(0.12 + Double(index) * 0.04) { [film] in
                film.stampTag(choice.0, from: ";", to: CGPoint(x: centre.x - size.width / 2 + Grid.part, y: y), lit: choice.0 == "D")
            }
        }
    }

    override func fold() {
        super.fold()
        guard film.isEnding else { return }
        film.home(inbox.window, to: key)
    }
}

final class FilmInbox {
    private static let reading = NSSize(width: FilmMail.size.width - FilmMail.list, height: FilmMail.size.height)
    private static let filter = NSRect(x: 232, y: 12, width: 78, height: 32)
    private static let letters: [Int: (title: String, body: [String])] = [
        0: ("Dinner on Friday", ["Can you come on Friday?", "We are at 14 Harbor Street, and the table is at eight."]),
        1: ("Your table for four", ["Your table is booked for Friday at eight.", "Ask for the one by the window."]),
        2: ("Photos from Sunday", ["Here is everything from Sunday.", "The one on the pier is my favorite."]),
    ]

    let window: FilmWindow
    private let look: Piece.Look
    private let reel: Reel
    private let pages: Piece
    private var rows: [Piece] = []
    private var places: [Spring] = []
    private var shown = Array(FilmMail.people.indices)

    init(_ look: Piece.Look, reel: Reel) {
        self.look = look
        self.reel = reel
        window = FilmWindow(look, reel: reel, from: NSRect(origin: .zero, size: FilmMail.size), corner: OpeningFilm.windowCorner, size: FilmMail.size,
                            fill: BarTheme.desk(\.window))
        pages = Piece(look, NSRect(x: FilmMail.list, y: 0, width: Self.reading.width, height: Self.reading.height), clips: true)
        let list = Piece(look, NSRect(x: 0, y: 0, width: FilmMail.list, height: FilmMail.size.height), fill: BarTheme.desk(\.sidebar), clips: true)
        window.content.addSublayer(pages)
        window.content.addSublayer(list)
        for index in FilmMail.people.indices {
            let row = Piece(look, NSRect(x: Grid.close, y: 0, width: FilmMail.list - Grid.group, height: FilmMail.row))
            rows.append(row)
            list.addSublayer(row)
            places.append(Spring(reel, [Grid.close, FilmMail.listTop + CGFloat(index) * FilmMail.row]) { [weak row] in
                row?.position = CGPoint(x: $0[0], y: $0[1])
            })
        }
        let button = Piece(look, Self.filter)
        button.draw { canvas in
            canvas.fill(canvas.bounds, BarTheme.desk(\.chosen), radius: BarTheme.controlRadius)
            canvas.words("Filter", in: canvas.bounds, role: .emphasis, color: BarTheme.desk(\.ink), align: .centre, centred: true)
        }
        list.addSublayer(button)
        window.content.addSublayer(FilmLights.piece(look))
        choose(0)
        pages.addSublayer(page(0))
    }

    private func choose(_ chosen: Int) {
        for (index, row) in rows.enumerated() {
            row.draw { FilmMail.person(FilmMail.people[index], in: $0.bounds, chosen: index == chosen, on: $0) }
        }
    }

    private func page(_ index: Int) -> Piece {
        let page = Piece(look, NSRect(origin: .zero, size: Self.reading), fill: BarTheme.desk(\.window))
        guard let letter = Self.letters[index] else { return page }
        page.draw { canvas in
            canvas.line(letter.title, at: NSPoint(x: FilmMail.edge, y: FilmMail.top), role: .largeFigure, color: BarTheme.desk(\.ink))
            canvas.line("From \(FilmMail.people[index].0)", at: NSPoint(x: FilmMail.edge, y: FilmMail.top + FilmMail.lineHeight + Grid.tight),
                        color: BarTheme.desk(\.quietInk))
            canvas.fill(NSRect(x: FilmMail.edge, y: FilmMail.rule, width: canvas.bounds.width, height: 1), BarTheme.desk(\.line))
            for (row, line) in letter.body.enumerated() {
                canvas.line(line, at: NSPoint(x: FilmMail.edge, y: FilmMail.lineTop + CGFloat(row) * FilmMail.leading), role: .field,
                            color: BarTheme.desk(\.ink))
            }
            let reply = NSRect(origin: Self.reply, size: FilmMail.send)
            canvas.fill(reply, BarTheme.desk(\.button), radius: BarTheme.controlRadius)
            canvas.words("Reply", in: reply, role: .emphasis, color: BarTheme.desk(\.buttonInk), align: .centre, centred: true)
        }
        return page
    }

    private static let reply = NSPoint(x: reading.width - FilmMail.edge - FilmMail.send.width, y: FilmMail.top)

    func read(_ index: Int) {
        choose(index)
        let page = page(index)
        pages.addSublayer(page)
        let slide = Spring(reel, [Self.reading.width]) { [weak page] in page?.position = CGPoint(x: $0[0], y: 0) }
        slide.go([0], Spring.Pull(170, 26))
    }

    func keep(_ people: [Int]) {
        shown = people
        for index in rows.indices {
            let slot = people.firstIndex(of: index)
            places[index].go([slot == nil ? -FilmMail.list : Grid.close, FilmMail.listTop + CGFloat(slot ?? index) * FilmMail.row],
                             Spring.Pull(170, 24))
        }
    }

    private func spot(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: window.box.to[0] + x, y: window.box.to[1] + y)
    }

    var filterSpot: CGPoint {
        spot(Self.filter.minX - Grid.group, Self.filter.minY - Grid.tight)
    }

    var replySpot: CGPoint {
        spot(FilmMail.list + Self.reply.x - Grid.part, Self.reply.y - Grid.part)
    }

    func rowSpot(_ slot: Int) -> CGPoint {
        spot(Grid.section, FilmMail.listTop + CGFloat(slot) * FilmMail.row + Grid.group)
    }

    func words(_ person: Int, first count: Int) -> NSRect {
        let slot = CGFloat(shown.firstIndex(of: person) ?? 0)
        let width = BarTheme.width(of: String(FilmMail.people[person].1.prefix(count)), in: .body, night: look.isNight)
        let at = spot(Grid.close + FilmMail.textSide, FilmMail.listTop + (slot + 0.5) * FilmMail.row + Grid.section - Grid.hair)
        return NSRect(x: at.x, y: at.y, width: width, height: FilmMail.under)
    }
}
