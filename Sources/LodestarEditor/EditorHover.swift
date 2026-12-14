import AppKit
import LodestarLanguage
import LodestarShell
import LodestarWindows

package final class EditorHover: NSObject {
    var marks: () -> [EditorController.Mark] = { [] }
    var accept: (EditorController.Mark) -> Void = { _ in }
    var ignore: (EditorController.Mark) -> Void = { _ in }
    var learn: (EditorController.Mark) -> Void = { _ in }
    package var learnable: (EditorController.Mark) -> Bool = { _ in false }
    var pointer: () -> CGPoint = EditorHover.systemPointer
    private let clock: Clock

    package init(clock: Clock = .live) {
        self.clock = clock
        super.init()
    }

    static let dwell: TimeInterval = 0.12
    static let linger: TimeInterval = 0.35
    static let rest: CGFloat = 4

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var dwellWork: DispatchWorkItem?
    private var dwellTarget: EditorIssue?
    private var dwellAnchor: CGPoint?
    private var leaveWork: DispatchWorkItem?
    private(set) var shown: EditorController.Mark?
    private(set) var panel: NSPanel?
    private let holder = NSView()
    private(set) var fixButton: RoomButton?
    private(set) var ignoreButton: RoomButton?
    private(set) var learnButton: RoomButton?
    private var cardFrame = CGRect.null

    private var watching = false

    var following: Bool {
        globalMonitor != nil
    }

    func start() {
        watching = true
        follow()
    }

    func stop() {
        watching = false
        hide()
    }

    private func follow() {
        let wanted = watching && (shown != nil || !marks().isEmpty)
        if wanted, globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in self?.moved() }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                self?.moved()
                return event
            }
        } else if !wanted, globalMonitor != nil {
            if let globalMonitor {
                NSEvent.removeMonitor(globalMonitor)
            }
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
            }
            globalMonitor = nil
            localMonitor = nil
        }
    }

    func marksChanged() {
        if let shown, !marks().contains(where: { $0.issue == shown.issue }) {
            hide()
            return
        }
        follow()
    }

    static func systemPointer() -> CGPoint {
        let location = NSEvent.mouseLocation
        let height = Screens.primaryHeight
        return CGPoint(x: location.x, y: height - location.y)
    }

    static func mark(at point: CGPoint, in marks: [EditorController.Mark]) -> EditorController.Mark? {
        marks.first { mark in
            let r = mark.rect
            return CGRect(x: r.minX - Grid.hair, y: r.minY - Grid.hair, width: r.width + Grid.tight, height: r.height + Grid.close).contains(point)
        }
    }

    func moved() {
        let point = pointer()
        if let shown {
            let overCard = cardFrame.insetBy(dx: -Grid.close, dy: -Grid.close).contains(point)
            let overWord = Self.mark(at: point, in: [shown]) != nil
            if overCard || overWord {
                leaveWork?.cancel(); leaveWork = nil; return
            }
        }
        guard let mark = Self.mark(at: point, in: marks()) else {
            cancelDwell()
            if shown != nil, leaveWork == nil {
                let work = DispatchWorkItem { [weak self] in self?.hide() }
                leaveWork = work
                clock.after(Self.linger, work)
            }
            return
        }
        guard mark.issue != shown?.issue else { return }
        if shown != nil {
            show(mark); return
        }
        if mark.issue == dwellTarget, let anchor = dwellAnchor, Self.resting(point, at: anchor) {
            return
        }
        cancelDwell()
        dwellTarget = mark.issue
        dwellAnchor = point
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let anchor = dwellAnchor
            dwellWork = nil
            dwellTarget = nil
            dwellAnchor = nil
            let now = pointer()
            guard let anchor, Self.resting(now, at: anchor),
                  let under = Self.mark(at: now, in: marks()), under.issue == mark.issue else { return }
            show(under)
        }
        dwellWork = work
        clock.after(Self.dwell, work)
    }

    private func cancelDwell() {
        dwellWork?.cancel()
        dwellWork = nil
        dwellTarget = nil
        dwellAnchor = nil
    }

    static func resting(_ point: CGPoint, at anchor: CGPoint) -> Bool {
        hypot(point.x - anchor.x, point.y - anchor.y) <= rest
    }

    func hide() {
        cancelDwell()
        leaveWork?.cancel()
        leaveWork = nil
        shown = nil
        cardFrame = .null
        panel?.orderOut(nil)
        follow()
    }

    static func answers(for issue: EditorIssue) -> (fix: String, written: String) {
        let fix: String = if let note = issue.note {
            note.prefix(1).uppercased() + note.dropFirst()
        } else if issue.replacement.isEmpty {
            "Remove"
        } else {
            issue.replacement
        }
        let written = issue.original.trimmingCharacters(in: .whitespaces)
        return (fix, written.isEmpty ? "Keep as written" : written)
    }

    package func show(_ mark: EditorController.Mark) {
        leaveWork?.cancel()
        leaveWork = nil
        let panel: NSPanel
        if let existing = self.panel {
            panel = existing
        } else {
            panel = Ceramic.makePanel(level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1))
            SoftShadow.host(holder, in: panel, cornerRadius: BarTheme.surfaceRadius)
            self.panel = panel
        }
        holder.subviews.forEach { $0.removeFromSuperview() }
        let root = NSView(frame: holder.bounds)
        root.autoresizingMask = [.width, .height]
        holder.addSubview(root)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)

        let words = Self.answers(for: mark.issue)
        let answers = NSStackView()
        answers.orientation = .horizontal
        answers.alignment = .centerY
        answers.spacing = Grid.tight
        answers.translatesAutoresizingMaskIntoConstraints = false
        func button(_ title: String, _ action: Selector, lit: Bool = false) -> RoomButton {
            let button = RoomButton(frame: .zero)
            button.answer = true
            button.title = title
            button.primary = lit
            button.target = self
            button.action = action
            answers.addArrangedSubview(button)
            return button
        }
        fixButton = button(words.fix, #selector(fixPressed), lit: true)
        ignoreButton = button(words.written, #selector(ignorePressed))
        ignoreButton?.setAccessibilityLabel("Keep \(words.written) as written")
        learnButton = learnable(mark) ? button("Learn", #selector(learnPressed)) : nil
        learnButton?.setAccessibilityLabel("Learn \(EditorController.word(mark.issue))")

        root.addSubview(answers)
        let inset = Grid.close
        NSLayoutConstraint.activate([
            answers.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            answers.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
        ])
        root.layoutSubtreeIfNeeded()
        let size = NSSize(width: (answers.fittingSize.width + inset * 2).rounded(.up),
                          height: (answers.fittingSize.height + inset * 2).rounded(.up))

        guard let primary = Screens.primary else { return }
        let height = primary.frame.maxY
        let screen = Screens.all.first { $0.frame.contains(NSPoint(x: mark.rect.midX, y: height - mark.rect.midY)) }
            ?? primary
        var top = (mark.rect.minY - Grid.close - size.height).rounded()
        if top < height - screen.visibleFrame.maxY {
            top = (mark.rect.maxY + Grid.close).rounded()
        }
        let x = min(max((mark.rect.minX - inset - Grid.hair).rounded(), screen.visibleFrame.minX + Grid.tight),
                    screen.visibleFrame.maxX - size.width - Grid.tight)
        cardFrame = CGRect(x: x, y: top, width: size.width, height: size.height)
        panel.setPaneFrame(NSRect(x: x, y: height - top - size.height, width: size.width, height: size.height),
                           display: true)
        panel.orderFrontRegardless()
        shown = mark
    }

    @objc private func fixPressed() {
        guard let mark = shown else { return }
        hide()
        accept(mark)
    }

    @objc private func ignorePressed() {
        guard let mark = shown else { return }
        hide()
        ignore(mark)
    }

    @objc private func learnPressed() {
        guard let mark = shown else { return }
        hide()
        learn(mark)
    }
}
