import AppKit
import LodestarConfig
import LodestarCore
import LodestarWindows

package final class StarNote {
    static let reach = Grid.part
    static let height: CGFloat = 36
    static let lineWidth: CGFloat = 1.5
    static let lineInset = Grid.section

    package var lesson: () -> StarLesson = { StarLesson() }
    package var setLesson: (StarLesson) -> Void = { _ in }
    package var trigger: () -> Config.Trigger = { .rightCommand }

    let panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
    private let root = NSView()
    private weak var host: NSWindow?
    private var answered = false
    private(set) var words: String?
    private(set) var placement: Placement?

    package init() {
        root.wantsLayer = true
        panel.contentView = root
        panel.ignoresMouseEvents = true
    }

    package var isUp: Bool {
        host != nil && panel.isVisible
    }

    package func surfaceShown(_ window: NSWindow, fresh: Bool) {
        guard window.isVisible, let content = window.contentView else { return }
        if fresh {
            leave()
            guard lesson().isDue, Self.star(in: content) != nil else { return }
            host = window
            answered = false
            var next = lesson()
            next.noteShown()
            setLesson(next)
        }
        guard host === window else { return }
        point(at: window)
    }

    package func surfaceHidden(_ window: NSWindow) {
        guard host === window else { return }
        leave()
    }

    package func starPressed() {
        guard isUp, !answered else { return }
        answered = true
        var next = lesson()
        next.noteAnswered()
        setLesson(next)
    }

    private func leave() {
        host?.removeChildWindow(panel)
        host = nil
        words = nil
        panel.orderOut(nil)
    }

    static func star(in view: NSView) -> Key? {
        stars(in: view).min { first, second in
            let a = first.convert(first.bounds, to: nil), b = second.convert(second.bounds, to: nil)
            return abs(a.minY - b.minY) > 1 ? a.minY < b.minY : a.minX < b.minX
        }
    }

    static func twice(in view: NSView) -> Bool {
        stars(in: view).contains(where: isTwice)
    }

    private static func isTwice(_ star: Key) -> Bool {
        star.superview?.subviews.contains { $0 is KeyTimes && !$0.isHidden } ?? false
    }

    static func doubled(in view: NSView) -> NSView? {
        guard let lowest = star(in: view), !isTwice(lowest) else { return nil }
        return stars(in: view).first(where: isTwice)?.superview
    }

    private static func stars(in view: NSView) -> [Key] {
        guard !view.isHidden else { return [] }
        if let key = view as? Key {
            return key.isStar ? [key] : []
        }
        return view.subviews.flatMap(stars)
    }

    struct Placement: Equatable {
        let box: NSRect
        let line: NSRect
    }

    static func place(key: NSRect, surface: NSRect, width: CGFloat, within visible: NSRect) -> Placement {
        let x = min(max(key.midX - lineInset, visible.minX + Grid.close), visible.maxX - width - Grid.close)
        let below = surface.minY - reach - height
        let stands = below >= visible.minY
        let box = NSRect(x: x.rounded(), y: stands ? below : surface.maxY + reach, width: width, height: height)
        let lineX = key.midX - lineWidth / 2
        let line = stands
            ? NSRect(x: lineX, y: box.maxY, width: lineWidth, height: key.minY - Grid.tight - box.maxY)
            : NSRect(x: lineX, y: key.maxY + Grid.tight, width: lineWidth, height: box.minY - key.maxY - Grid.tight)
        return Placement(box: box, line: line)
    }

    static func beside(strokes: NSRect, surface: NSRect, width: CGFloat, within visible: NSRect) -> Placement? {
        let box = NSRect(x: surface.maxX + reach, y: (strokes.midY - height / 2).rounded(), width: width, height: height)
        guard box.maxX <= visible.maxX - Grid.close, box.minY >= visible.minY, box.maxY <= visible.maxY else { return nil }
        let start = strokes.maxX + Grid.tight
        return Placement(box: box, line: NSRect(x: start, y: strokes.midY - lineWidth / 2,
                                                width: box.minX - start, height: lineWidth))
    }

    private func point(at window: NSWindow) {
        guard let content = window.contentView, let key = Self.star(in: content) else {
            leave()
            return
        }
        content.layoutSubtreeIfNeeded()
        let sentence = StarLesson.words(for: trigger(), twice: Self.twice(in: content))
        let label = BarTheme.label(sentence, role: .body)
        let size = label.fittingSize
        let width = ceil(size.width) + Grid.part * 2
        let surface = SoftShadow.inset(window.frame), visible = ActivePolicy.presentationFrame
        let aside = Self.doubled(in: content).flatMap { strokes in
            Self.beside(strokes: window.convertToScreen(strokes.convert(strokes.bounds, to: nil)), surface: surface,
                        width: width, within: visible)
        }
        let at = window.convertToScreen(key.convert(key.bounds, to: nil))
        let placed = aside ?? Self.place(key: at, surface: surface, width: width, within: visible)
        placement = placed

        root.subviews.forEach { $0.removeFromSuperview() }
        let frame = SoftShadow.outset(placed.box.union(placed.line))
        panel.setFrame(frame, display: false)
        root.frame = NSRect(origin: .zero, size: frame.size)

        let box = SoftShadow.object(radius: BarTheme.controlRadius + Grid.tight)
        Ceramic.installPane(in: box, cornerRadius: box.radius)
        box.frame = placed.box.offsetBy(dx: -frame.minX, dy: -frame.minY)
        label.frame = NSRect(x: Grid.part, y: ((Self.height - size.height) / 2).rounded(),
                             width: ceil(size.width), height: size.height)
        box.addSubview(label)
        root.addSubview(box)
        Ceramic.frontEdges(in: box)

        let line = ToneView(fill: BarTheme.accent)
        line.frame = placed.line.offsetBy(dx: -frame.minX, dy: -frame.minY)
        root.addSubview(line)

        words = sentence
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.staticText)
        root.setAccessibilityLabel(sentence)
        if panel.parent !== window {
            panel.level = window.level
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFrontRegardless()
    }
}
