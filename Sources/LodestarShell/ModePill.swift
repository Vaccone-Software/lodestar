import AppKit
import LodestarCore
import LodestarWindows

package final class ModePill {
    package enum Mode: Equatable {
        case scroll, click, select, editor
        case opening

        var symbol: Glyph {
            switch self {
            case .opening: .open
            case .scroll: .scroll
            case .click: .click
            case .select: .select
            case .editor: .editor
            }
        }

        var word: String {
            switch self {
            case .opening: "Opening"
            case .scroll: "Scroll"
            case .click: "Click"
            case .select: "Select"
            case .editor: "Editor"
            }
        }
    }

    package struct State: Equatable {
        package var mode: Mode
        var app: String
        var icon: NSImage?
        var listening: Bool
        var text: String?
        var anchored: String?
        var offer: Offer?

        package static func == (lhs: State, rhs: State) -> Bool {
            lhs.mode == rhs.mode && lhs.app == rhs.app && lhs.listening == rhs.listening
                && lhs.text == rhs.text && lhs.anchored == rhs.anchored && lhs.icon === rhs.icon
                && lhs.offer == rhs.offer
        }

        package init(mode: Mode, app: String, icon: NSImage? = nil, listening: Bool, text: String? = nil, anchored: String? = nil, offer: Offer? = nil) {
            self.mode = mode
            self.app = app
            self.icon = icon
            self.listening = listening
            self.text = text
            self.anchored = anchored
            self.offer = offer
        }
    }

    package struct Offer: Equatable {
        var key: String
        var words: String
        var lit: Bool

        package init(key: String, words: String, lit: Bool) {
            self.key = key
            self.words = words
            self.lit = lit
        }
    }

    enum Piece: Equatable {
        case symbol(Glyph), modeWord(String), caret, text(String), anchored(String), appWord(String), appIcon
        case offer(Offer)
    }

    static func layout(for state: State) -> [Piece] {
        let tail: Piece = state.icon == nil ? .appWord(state.app) : .appIcon
        if state.text != nil || state.anchored != nil {
            var center: [Piece] = []
            if let anchored = state.anchored {
                center.append(.anchored(anchored))
            }
            if let text = state.text {
                center.append(.text(text))
            } else if state.listening {
                center.append(.caret)
            }
            return [.symbol(state.mode.symbol)] + center + [tail]
        }
        var pieces: [Piece] = [.symbol(state.mode.symbol), .modeWord(state.mode.word)]
        if state.listening {
            pieces.append(.caret)
        }
        if let offer = state.offer {
            pieces.append(.offer(offer))
        }
        pieces.append(.appWord(state.app))
        if state.icon != nil {
            pieces.append(.appIcon)
        }
        return pieces
    }

    static let height: CGFloat = BarTheme.pillHeight
    static let inset = Grid.section
    static let wingGap = Grid.section
    static let wordGap = Grid.part
    static let rise: CGFloat = 96
    static let iconSize = BarTheme.symbolSize
    static let leastWidth: CGFloat = 160
    static let mostWidth: CGFloat = 1100

    static let textRole = BarTheme.Role.typed

    private let panel: NSPanel
    private let root = AppearanceRoot()
    let recess = Recess()
    private var hover: RecessHover?
    private var content: NSStackView?
    package private(set) var state: State?
    package var isVisible: Bool {
        panel.isVisible
    }

    var frame: NSRect {
        panel.paneFrame
    }

    #if DEBUG
        var drawnRoot: NSView {
            root
        }
    #endif
    private(set) var offset = NSPoint.zero
    private var moveObserver: Any?
    private var placing = false

    package init() {
        panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        Movable.enable(panel)
        recess.onChange = { [weak self] in self?.root.redrawAll() }
        hover = RecessHover(root, recess: recess)
        root.onAppearance = { [weak self] in
            guard let self, panel.isVisible else { return }
            present()
        }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main,
        ) { [weak self] _ in self?.noteMoved() }
    }

    deinit {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
    }

    private func noteMoved() {
        guard !placing, panel.isVisible else { return }
        remember(origin: panel.paneFrame.origin)
    }

    func remember(origin: NSPoint) {
        let home = Self.home(for: panel.paneFrame.size)
        offset = NSPoint(x: origin.x - home.x, y: origin.y - home.y)
    }

    static func home(for size: NSSize) -> NSPoint {
        let visible = ActivePolicy.presentationFrame
        return NSPoint(x: visible.midX - size.width / 2, y: visible.minY + rise)
    }

    package func show(_ state: State) {
        if state == self.state, panel.isVisible {
            return
        }
        self.state = state
        build(state)
        present()
        recess.touch()
    }

    package func hide() {
        recess.stop()
        state = nil
        keys?.removeFromSuperview()
        keys = nil
        keyEdges = []
        panel.orderOut(nil)
    }

    private var keys: NSView?
    private var keyEdges: [NSLayoutConstraint] = []
    package var keysShown: Bool {
        keys != nil
    }

    package func toggleKeys(_ sections: [CheatSheet.Section]) {
        if keysShown {
            hideKeys()
        } else {
            showKeys(sections)
        }
    }

    func showKeys(_ sections: [CheatSheet.Section]) {
        guard panel.isVisible, let content else { return }
        recess.touch()
        keys?.removeFromSuperview()
        let columns = CheatSheet.columns(sections)
        root.addSubview(columns)
        // Below the window-size priority, or AppKit sizes the window itself first and the row sits off centre.
        let width = columns.fittingSize.width
        let edges = [
            columns.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.inset),
            columns.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: Self.inset),
            columns.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Self.inset),
        ]
        for edge in edges {
            edge.priority = .init(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 1)
        }
        keyEdges = edges
        NSLayoutConstraint.activate(edges + [
            columns.widthAnchor.constraint(equalToConstant: width),
            columns.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            columns.bottomAnchor.constraint(equalTo: content.topAnchor, constant: -Self.wingGap),
        ])
        keys = columns
        placing = true
        KeysSheet.open(panel, to: SoftShadow.outset(frameForContent())) { [weak self] in self?.placing = false }
    }

    package func hideKeys() {
        guard let going = keys else { return }
        recess.touch()
        keys = nil
        NSLayoutConstraint.deactivate(keyEdges)
        keyEdges = []
        placing = true
        KeysSheet.close(panel, to: SoftShadow.outset(frameForContent()), removing: going) { [weak self] in self?.placing = false }
    }

    private func build(_ state: State) {
        content?.removeFromSuperview()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let pieces = Self.layout(for: state)
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                stack.addArrangedSubview(Self.gap(Self.gapBefore(piece, after: pieces[index - 1])))
            }
            stack.addArrangedSubview(view(for: piece, state: state))
        }

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Self.inset),
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.height / 2),
        ])
        content = stack
    }

    private static func gapBefore(_ piece: Piece, after previous: Piece) -> CGFloat {
        switch (previous, piece) {
        case (.symbol, .modeWord), (.appWord, .appIcon), (.anchored, .text), (.anchored, .caret): wordGap
        default: wingGap
        }
    }

    private static func gap(_ width: CGFloat) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
        return view
    }

    private func view(for piece: Piece, state: State) -> NSView {
        switch piece {
        case let .symbol(name):
            let view = GlyphView(name, description: state.mode.word)
            view.contentTintColor = recess.ink
            view.setContentHuggingPriority(.required, for: .horizontal)
            return view
        case let .modeWord(word):
            return Self.label(word, role: .body, color: recess.ink)
        case let .offer(offer):
            return Keycaps.line([.init([offer.key], offer.words, lit: offer.lit, quiet: !offer.lit)])
        case let .appWord(word):
            return Self.label(word, role: .body, color: recess.quietInk)
        case .appIcon:
            let view = NSImageView(image: state.icon ?? NSImage())
            view.imageScaling = .scaleProportionallyUpOrDown
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalToConstant: Self.iconSize),
                view.heightAnchor.constraint(equalToConstant: Self.iconSize),
            ])
            return view
        case .caret:
            return Self.caret(alpha: 0.55)
        case let .anchored(word):
            let label = Self.label(word, role: Self.textRole, color: recess.ink)
            let dot = Self.label("·", role: .body, color: recess.quietInk)
            let pair = NSStackView(views: [label, dot])
            pair.orientation = .horizontal
            pair.alignment = .centerY
            pair.spacing = Self.wordGap
            pair.translatesAutoresizingMaskIntoConstraints = false
            return pair
        case let .text(text):
            let label = Self.label(text, role: Self.textRole, color: recess.ink)
            let slot = NSStackView(views: [label, Self.caret(alpha: 1)])
            slot.orientation = .horizontal
            slot.alignment = .centerY
            slot.spacing = Grid.tight
            slot.translatesAutoresizingMaskIntoConstraints = false
            return slot
        }
    }

    private static func label(_ text: String, role: BarTheme.Role, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
        return field
    }

    private static func caret(alpha: CGFloat) -> NSView {
        let view = ToneView(fill: BarTheme.inkAt(alpha))
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: BarTheme.caretWidth),
            view.heightAnchor.constraint(equalToConstant: BarTheme.bodyCaretHeight),
        ])
        return view
    }

    private func present() {
        placing = true
        panel.setPaneFrame(frameForContent(), display: true)
        placing = false
        panel.orderFrontRegardless()
    }

    func frameForContent() -> NSRect {
        root.layoutSubtreeIfNeeded()
        var size = root.fittingSize
        if keys == nil {
            size.height = Self.height
        }
        size.width = min(max(size.width.rounded(.up), Self.leastWidth), Self.mostWidth)
        size.height = size.height.rounded(.up)
        let rowSize = NSSize(width: size.width, height: Self.height)
        let home = Self.home(for: rowSize)
        let visible = ActivePolicy.presentationFrame
        var origin = NSPoint(x: home.x + offset.x, y: home.y + offset.y)
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        return NSRect(origin: origin, size: size)
    }
}
