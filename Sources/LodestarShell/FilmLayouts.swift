import AppKit
import LodestarCore

final class LayoutsDoor: FilmDoor {
    private let mail: FilmMail
    private let notes: FilmWindow
    private static let mailMoved = NSRect(x: 236, y: 96, width: 690, height: 400)
    private static let notesMoved = NSRect(x: 730, y: 40, width: 440, height: 380)

    init(film: OpeningFilm) {
        mail = FilmMail(film.look, reel: film.reel, from: NSRect(origin: .zero, size: OpeningFilm.left.size), corner: OpeningFilm.windowCorner,
                        spellsWell: true)
        notes = FilmNotes.window(film.look, reel: film.reel, from: NSRect(origin: .zero, size: OpeningFilm.right.size), corner: OpeningFilm.windowCorner)
        super.init(film: film, name: "Layouts", key: "'")
    }

    override var opensWith: [String] {
        []
    }

    override var labels: [String: Label] {
        Self.plain("abcdefghijklmnopqrstuvxyz").merging([
            "w": pair, "shift": Self.name("Save"), "'": Self.name("Save", "over"), "delete": Self.name("Delete"),
        ]) { $1 }
    }

    private var pair: Label {
        Label(lines: ["Mail", "Notes"].map { StarMapView.Line(text: $0) }, icons: ["Mail", "Notes"].compactMap { film.icons[$0] })
    }

    override func open(_ beat: Opening.Beat) {
        switch beat {
        case .layouts:
            mail.squeeze(true)
            arrive([(mail.window, OpeningFilm.left), (notes, OpeningFilm.right)]) {}
            film.lasts(0.8)
        case .moved:
            mail.window.box.go(FilmWindow.values(Self.mailMoved, OpeningFilm.windowCorner), Spring.Pull(80, 13))
            notes.box.go(FilmWindow.values(Self.notesMoved, OpeningFilm.windowCorner), Spring.Pull(70, 12))
            film.lasts(0.5)
        default: break
        }
    }

    override func play(_ beat: Opening.Beat) {
        switch beat {
        case .layouts, .moved: film.lasts(0.3)
        case .save:
            film.keys.teach("shift", .name("Save"))
            for window in [mail.window, notes] {
                let sheet = FilmWindow(film.look, reel: film.reel, from: window.frame, corner: OpeningFilm.windowCorner, size: window.frame.size,
                                       fill: BarTheme.paneFill)
                film.above.addSublayer(sheet.sheet)
                film.home(sheet, to: "w")
            }
            film.reel.after(film.reel.calm ? 0 : 0.33) { [film, pair] in film.keys.teach("w", pair) }
            film.speak("Saved on W.")
            film.lasts(1.5)
        case .restore:
            mail.window.box.go(FilmWindow.values(OpeningFilm.left, OpeningFilm.windowCorner), Spring.Pull(130, 17))
            notes.box.go(FilmWindow.values(OpeningFilm.right, OpeningFilm.windowCorner), Spring.Pull(130, 16))
            film.speak("Right where they were.")
            film.lasts(1.5)
        default: break
        }
    }

    override func beat() {
        mail.beat()
    }

    override func fold() {
        super.fold()
        film.home(mail.window, to: "w")
        film.home(notes, to: "w")
    }
}
