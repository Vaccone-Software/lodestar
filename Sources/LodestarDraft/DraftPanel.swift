import AppKit
import LodestarCore
import LodestarLanguage
import LodestarShell
import LodestarText
import LodestarWindows

struct DraftView {
    let buffer: Draft.Buffer
    let mode: Draft.Mode
    var editor: Vim.Mode = .normal
    var selection: Range<Int>?
    var findTargets: [Int] = []
    var editorMarks: [NSRange] = []
    var pending = false
    let speech: SpeechState?
    var input: String?
    var level: Float = 0
    var inputs: [String] = []
    var systemInput: String?
    var chosenInput: String?
    var micOn = false
    var silent = false
    var retrying = false
    var finishing = false
    let destination: (name: String, icon: NSImage?)?
    let replacing: Bool
    struct Card {
        let name: String
        let icon: NSImage?
        let detail: String
    }

    var card: Card?
    var width: CGFloat?
    var standsAbove: CGFloat = 0
    var expanded = false
    var wet: Range<Int>?
    var revised: [Range<Int>] = []
    var style = Draft.EditingStyle.standard

    var role: BarTheme.Role {
        Self.role(for: style)
    }

    static func role(for style: Draft.EditingStyle) -> BarTheme.Role {
        style == .vim ? .draft : .body
    }
}

final class VoiceLight: NSView {
    enum State: Equatable {
        case off
        case waiting
        case listening(Float)
    }

    private let stroke = CAShapeLayer()
    static let floor: CGFloat = 0.22
    static let lineWidth: CGFloat = 2
    private(set) var length: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stroke.fillColor = nil
        stroke.lineWidth = Self.lineWidth
        stroke.lineCap = .round
        stroke.strokeStart = 0.5
        stroke.strokeEnd = 0.5
        layer?.addSublayer(stroke)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Microphone")
        setAccessibilityValue("off")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stroke.frame = bounds
        stroke.path = Self.edge(in: bounds)
        CATransaction.commit()
    }

    static func edge(in bounds: NSRect) -> CGPath {
        let inset = lineWidth / 2
        let r = BarTheme.surfaceRadius - inset
        let left = bounds.minX + inset, right = bounds.maxX - inset, top = bounds.maxY - inset
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: top - r))
        path.addArc(center: CGPoint(x: left + r, y: top - r), radius: r,
                    startAngle: .pi, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: right - r, y: top))
        path.addArc(center: CGPoint(x: right - r, y: top - r), radius: r,
                    startAngle: .pi / 2, endAngle: 0, clockwise: true)
        return path
    }

    private(set) var state: State = .off

    func show(level: Float?) {
        show(level.map(State.listening) ?? .off)
    }

    private var painted: NSColor?

    private func paint(_ color: NSColor) {
        painted = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stroke.strokeColor = Ceramic.resolved(color, in: self)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let painted {
            paint(painted)
        }
    }

    private enum ModeKind: Equatable {
        case off
        case waiting
        case listening
    }

    private var lastMode: ModeKind?

    func show(_ state: State) {
        self.state = state
        let mode: ModeKind
        let target: CGFloat
        switch state {
        case .off:
            mode = .off
            target = 0
        case .waiting:
            mode = .waiting
            target = Self.floor
        case let .listening(level):
            mode = .listening
            target = Motion.reduced
                ? 1 : Self.floor + (1 - Self.floor) * CGFloat(max(0, min(1, level)))
        }
        if mode != lastMode {
            lastMode = mode
            switch mode {
            case .off:
                setAccessibilityValue("off")
            case .waiting:
                paint(BarTheme.secondaryColor)
                setAccessibilityValue("not listening")
            case .listening:
                paint(BarTheme.readableAccent)
                setAccessibilityValue("listening")
            }
        }
        guard target != length else { return }
        let falling = target < length
        length = target
        let from = (start: stroke.presentation()?.strokeStart ?? stroke.strokeStart,
                    end: stroke.presentation()?.strokeEnd ?? stroke.strokeEnd)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stroke.removeAllAnimations()
        stroke.strokeStart = 0.5 - target / 2
        stroke.strokeEnd = 0.5 + target / 2
        CATransaction.commit()
        if falling, target > 0, !Motion.reduced {
            for (key, from, to) in [("strokeStart", from.start, stroke.strokeStart),
                                    ("strokeEnd", from.end, stroke.strokeEnd)]
            {
                let fall = CABasicAnimation(keyPath: key)
                fall.fromValue = from
                fall.toValue = to
                fall.duration = Motion.meterFall
                fall.timingFunction = Motion.curve
                stroke.add(fall, forKey: key)
            }
        }
    }

    var fallingAnimations: [CABasicAnimation] {
        (stroke.animationKeys() ?? []).compactMap { stroke.animation(forKey: $0) as? CABasicAnimation }
    }
}

struct DraftPointerEvent {
    enum Kind { case down, dragged, up }
    let kind: Kind
    let point: NSPoint
    let clicks: Int
    let shift: Bool
}

final class DraftTextView: NSTextView {
    var onPointer: ((DraftPointerEvent) -> Void)?

    override var acceptsFirstResponder: Bool {
        false
    }

    override var needsPanelToBecomeKey: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    private func report(_ kind: DraftPointerEvent.Kind, _ event: NSEvent) {
        onPointer?(DraftPointerEvent(kind: kind, point: event.locationInWindow,
                                     clicks: event.clickCount, shift: event.modifierFlags.contains(.shift)))
    }

    override func mouseDown(with event: NSEvent) {
        report(.down, event)
    }

    override func mouseDragged(with event: NSEvent) {
        report(.dragged, event)
    }

    override func mouseUp(with event: NSEvent) {
        report(.up, event)
    }

    override func rightMouseDown(with _: NSEvent) {}
    override func otherMouseDown(with _: NSEvent) {}
    override func menu(for _: NSEvent) -> NSMenu? {
        nil
    }

    private var beam: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let beam {
            removeTrackingArea(beam)
        }
        let area = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        beam = area
    }

    var beamArea: NSTrackingArea? {
        beam
    }

    override func cursorUpdate(with _: NSEvent) {
        NSCursor.iBeam.set()
    }
}

final class DraftMargin: NSView {
    weak var words: DraftTextView?

    override var acceptsFirstResponder: Bool {
        false
    }

    override var needsPanelToBecomeKey: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        words?.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        words?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        words?.mouseUp(with: event)
    }

    override func rightMouseDown(with _: NSEvent) {}
    override func otherMouseDown(with _: NSEvent) {}

    private var beam: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let beam {
            removeTrackingArea(beam)
        }
        let area = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        beam = area
    }

    override func cursorUpdate(with _: NSEvent) {
        NSCursor.iBeam.set()
    }
}

package final class DraftPanel {
    package static func draftSections(style: Draft.EditingStyle, editor: Vim.Mode, card: Bool) -> [CheatSheet.Section] {
        let commit = card ? "Save to the card" : "Paste where ⏎ lands"
        let leave = card ? "Back to the clipboard" : "Close, kept in the clipboard"
        switch editor {
        case .insert:
            return [
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                    GuideRow(key: "⇧⏎", label: "Start a new line"),
                    GuideRow(key: "esc", label: style == .vim ? "Stop typing, start editing" : leave),
                ]),
                .init(header: "Dictation", rows: [
                    GuideRow(keys: ["lode", "."], label: "Turn dictation on"),
                    GuideRow(keys: ["lode", "⇧."], label: "Turn dictation off"),
                ] + (style == .standard && !card
                    ? [GuideRow(key: "⇧← ⇧→", label: "Select, then speak to replace it")] : [])),
            ]
        case .normal:
            return [
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                    GuideRow(key: "i a", label: "Back to typing, before or after"),
                    GuideRow(key: "zo zc", label: "The whole text · three lines"),
                    GuideRow(key: "esc", label: leave),
                ]),
                .init(header: "Move", rows: [
                    GuideRow(key: "h j k l", label: "Left, down, up, right"),
                    GuideRow(key: "w b", label: "Forward a word · back one"),
                    GuideRow(key: "0 $", label: "Start of the line · end of it"),
                    GuideRow(key: "f t", label: "Onto · just before a letter"),
                ]),
                .init(header: "Change", rows: [
                    GuideRow(key: "d c y", label: "Delete · change · copy, then a move"),
                    GuideRow(key: "i a", label: "Inside · around, after a verb"),
                    GuideRow(key: "q b", label: "Any quote · any bracket"),
                    GuideRow(keys: ["s", "a"], label: "Wrap · sd unwrap · sr swap"),
                    GuideRow(key: "crp crc crs", label: "A name in code: PascalCase · camelCase · snake_case · cr- kebab"),
                ]),
                .init(header: "Marks", rows: [
                    GuideRow(key: "]s [s", label: "Next mark · the one before"),
                    GuideRow(key: "z=", label: "Take its fix"),
                    GuideRow(key: "zg", label: "Learn the word"),
                ]),
            ]
        case .visual:
            return [
                .init(header: "Selection", rows: [
                    GuideRow(key: "d c y", label: "Delete, change, copy it"),
                    GuideRow(key: "h j k l", label: "Grow it · w b by word"),
                    GuideRow(keys: ["s", "a"], label: "Wrap it in quotes or brackets"),
                    GuideRow(key: "esc", label: "Back to normal mode"),
                ]),
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                ]),
            ]
        }
    }

    let panel: NSPanel
    private let root = AppearanceRoot()
    private let gate: PointerGate
    private var target: NSRect?
    private var backdrop: NSView?

    private let registerIcon = NSImageView()
    private let registerName = NSTextField(labelWithString: "")
    private let registerNote = NSTextField(labelWithString: "")
    private let inputButton = InputButton(frame: .zero)
    private let inputMenu = InputMenu()
    private var inputChoices: [InputMenu.Choice] = []
    private var inputChosen = 0
    private let voiceLight = VoiceLight(frame: .zero)

    private(set) var expanded = false
    private var windowTop: Int?
    private var adopted = false

    let textView = DraftTextView()
    private let scroll = NSScrollView()
    private let caret = NSView()
    private let textMargin = DraftMargin()
    private var keysView: NSView?
    private(set) var keysShown = false

    var onChooseInput: ((String?) -> Void)?
    var onPointer: ((DraftPointerEvent) -> Void)?

    static let measure = 66

    private static let measureSample = "The flex container has a gap of twelve but the cards still touch, so something is overriding it, probably the margin reset in globals.css. Check whether the card component sets its own margin and if it does, remove it."

    private static var readingWidthCache: [ObjectIdentifier: CGFloat] = [:]

    static func readingWidth(for role: BarTheme.Role) -> CGFloat {
        let font = role.font
        let key = ObjectIdentifier(font)
        if let cached = readingWidthCache[key] {
            return cached
        }
        let sample = measureSample as NSString
        let average = sample.size(withAttributes: [.font: font]).width / CGFloat(sample.length)
        let width = (average * CGFloat(measure) + padX * 2).rounded(.up)
        readingWidthCache[key] = width
        return width
    }

    private static let copiedIcon: NSImage = .glyph(.copied, size: BarTheme.glyph, description: "clipboard") {
        BarTheme.secondaryColor
    }

    static let margin = Grid.group
    private static let padX = Grid.section
    private static let footHeight: CGFloat = 32
    private static let padTop = Grid.part
    private static let keysAbove: CGFloat = Grid.section
    private static let leastInputWidth: CGFloat = 80
    static let compactLines = 3
    private static var spaceWidth: CGFloat {
        BarTheme.spaceWidth(in: .draft)
    }

    static var ground: NSColor {
        BarTheme.ground
    }

    static var wetInk: NSColor {
        BarTheme.secondaryColor
    }

    var isVisible: Bool {
        panel.isVisible
    }

    init() {
        panel = Ceramic.makePanel(level: .statusBar)
        panel.becomesKeyOnlyIfNeeded = true
        gate = SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        backdrop = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)

        registerName.setRole(.body)
        registerName.textColor = BarTheme.ink
        registerName.lineBreakMode = .byTruncatingTail
        registerNote.setRole(.meta)
        registerNote.textColor = BarTheme.secondaryColor
        registerNote.lineBreakMode = .byTruncatingTail

        inputButton.onClick = { [weak self] in self?.toggleInputMenu() }
        inputMenu.owner = panel
        inputMenu.onChoose = { [weak self] device in self?.onChooseInput?(device) }

        textView.isEditable = false
        textView.isSelectable = false
        textView.onPointer = { [weak self] event in
            guard let self else { return }
            if event.kind == .down {
                gate.held = true
            }
            if event.kind == .up {
                gate.held = false
            }
            onPointer?(event)
        }
        textView.drawsBackground = false
        textView.followLook()
        textView.textColor = BarTheme.ink
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        // AppKit insets a scroll view's content on its own, which clipped a line at each end of the fold.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero

        caret.wantsLayer = true
        caret.layer?.cornerRadius = BarTheme.markRadius

        textMargin.words = textView
        for view in [textMargin, registerIcon, registerName, registerNote, inputButton,
                     caret, scroll, voiceLight]
        {
            root.addSubview(view)
        }
        // A frame animation runs no layout pass; autoresizing masks carry the frame-placed views through it.
        root.autoresizesSubviews = true
        backdrop?.autoresizingMask = [.width, .height]
        for view in [registerIcon, registerName, registerNote, inputButton] {
            view.autoresizingMask = [.maxYMargin]
        }
        scroll.autoresizingMask = [.width, .height]
        textMargin.autoresizingMask = [.width, .height]
        voiceLight.autoresizingMask = [.width, .height]
    }

    func toggleInputMenu() {
        if inputMenu.isVisible {
            inputMenu.hide()
        } else {
            inputMenu.present(inputChoices, chosen: inputChosen, beside: frame)
        }
    }

    func hide() {
        keysView?.removeFromSuperview()
        keysView = nil
        keysShown = false
        lastView = nil
        expanded = false
        windowTop = nil
        adopted = false
        inputMenu.hide()
        target = nil
        voiceLight.show(level: nil)
        gate.stop()
        panel.orderOut(nil)
    }

    var frame: NSRect {
        target ?? SoftShadow.inset(panel.frame)
    }

    var takesPointer: Bool {
        gate.open
    }

    func gatePointer(at point: NSPoint) {
        gate.update(pointer: point)
    }

    var caretFrame: NSRect {
        caret.frame
    }

    var caretShown: Bool {
        !caret.isHidden
    }

    var caretColor: NSColor? {
        caret.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
    }

    var registerViews: [(String, NSView)] {
        [("icon", registerIcon), ("name", registerName),
         ("note", registerNote), ("input", inputButton)]
    }

    var registerText: String {
        registerName.stringValue
    }

    var registerDetail: String {
        registerNote.stringValue
    }

    var keysText: String {
        guard let keysView else { return "" }
        var out: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField {
                out.append(field.stringValue)
            }
            view.subviews.forEach(walk)
        }
        walk(keysView)
        return out.joined(separator: " ")
    }

    var footShown: Bool {
        !registerName.isHidden
    }

    var inputNamed: Bool {
        !inputButton.isHidden
    }

    var inputTitle: String {
        inputButton.title
    }

    var inputMenuForTests: InputMenu {
        inputMenu
    }

    var lightLength: CGFloat {
        voiceLight.length
    }

    var lightState: VoiceLight.State {
        voiceLight.state
    }

    var textFrame: NSRect {
        scroll.frame
    }

    var keysFrame: NSRect {
        keysView?.frame ?? .zero
    }

    var textOverflows: Bool {
        scroll.hasVerticalScroller
    }

    var textScrollOrigin: CGFloat {
        scroll.contentView.bounds.origin.y
    }

    func width(for text: String, style: Draft.EditingStyle) -> CGFloat {
        let font = DraftView.role(for: style).font
        let screen = ActivePolicy.presentationFrame
        var longest: CGFloat = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let measured = (String(line) as NSString).size(withAttributes: [.font: font]).width
            longest = max(longest, measured)
        }
        let asked = (longest + Self.padX * 2 + 8).rounded(.up)
        return min(max(Self.readingWidth(for: DraftView.role(for: style)), asked), screen.width - Self.margin * 2)
    }

    func visualMove(from index: Int, down: Bool, in buffer: Draft.Buffer) -> Int? {
        guard buffer.ghost.isEmpty,
              let layout = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, storage.length > 0 else { return nil }
        let text = storage.string as NSString
        let utf16 = offsets(of: buffer)[min(index, buffer.count)]
        let glyph = layout.glyphIndexForCharacter(at: min(utf16, max(0, text.length - 1)))
        var fragmentRange = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragmentRange)
        let x = layout.location(forGlyphAt: glyph).x
        let neighborGlyph = down ? NSMaxRange(fragmentRange) : fragmentRange.location - 1
        guard neighborGlyph >= 0, neighborGlyph < layout.numberOfGlyphs else { return nil }
        var neighborRange = NSRange()
        let neighbor = layout.lineFragmentRect(forGlyphAt: neighborGlyph, effectiveRange: &neighborRange)
        let landingGlyph = layout.glyphIndex(for: NSPoint(x: x, y: neighbor.midY), in: container)
        let landingUTF16 = layout.characterIndexForGlyph(at: landingGlyph)
        return offsets(of: buffer).character(atUTF16: min(landingUTF16, text.length))
    }

    private func caretLine(atUTF16 offset: Int) -> (rect: NSRect, glyphs: NSRange, x: CGFloat)? {
        guard let layout = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, storage.length > 0, layout.numberOfGlyphs > 0 else { return nil }
        let text = storage.string as NSString
        if offset >= text.length, text.character(at: text.length - 1) == 0x0A {
            let extra = layout.extraLineFragmentRect
            guard extra.height > 0 else { return nil }
            return (extra, NSRange(location: layout.numberOfGlyphs, length: 0), extra.minX)
        }
        let glyph = layout.glyphIndexForCharacter(at: min(offset, text.length - 1))
        var range = NSRange()
        let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
        let x = offset >= text.length
            ? layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
            : rect.minX + layout.location(forGlyphAt: glyph).x
        return (rect, range, x)
    }

    func caretMove(from index: Int, down: Bool, in buffer: Draft.Buffer) -> Int? {
        guard let layout = textView.layoutManager,
              let here = caretLine(atUTF16: utf16Offset(ofCharacter: index, in: buffer)) else { return nil }
        let neighbor: NSRect
        if down {
            let next = NSMaxRange(here.glyphs)
            guard here.glyphs.length > 0 else { return nil }
            if next < layout.numberOfGlyphs {
                neighbor = layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil)
            } else if layout.extraLineFragmentRect.height > 0 {
                return buffer.count
            } else {
                return nil
            }
        } else {
            let previous = here.glyphs.length == 0 ? layout.numberOfGlyphs - 1 : here.glyphs.location - 1
            guard previous >= 0 else { return nil }
            neighbor = layout.lineFragmentRect(forGlyphAt: previous, effectiveRange: nil)
        }
        return hit(atContainerPoint: NSPoint(x: here.x, y: neighbor.midY), in: buffer).insertion
    }

    func lineBounds(containing index: Int, in buffer: Draft.Buffer) -> Range<Int>? {
        guard let layout = textView.layoutManager, let storage = textView.textStorage,
              let line = caretLine(atUTF16: utf16Offset(ofCharacter: index, in: buffer)) else { return nil }
        if line.glyphs.length == 0 {
            return buffer.count ..< buffer.count
        }
        let text = storage.string as NSString
        let span = layout.characterRange(forGlyphRange: line.glyphs, actualGlyphRange: nil)
        var end = NSMaxRange(span)
        if text.character(at: end - 1) == 0x0A {
            end -= 1
        } else if end < text.length {
            while end > span.location, text.character(at: end - 1) == 0x20 {
                end -= 1
            }
        }
        let lower = characterOffset(ofUTF16: span.location, in: buffer)
        return lower ..< max(lower, characterOffset(ofUTF16: end, in: buffer))
    }

    private func visualLines() -> [NSRect] {
        guard let layout = textView.layoutManager, layout.numberOfGlyphs > 0 else { return [] }
        var lines: [NSRect] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, _, _ in lines.append(rect)
        }
        let extra = layout.extraLineFragmentRect
        if extra.height > 0 {
            lines.append(extra)
        }
        return lines
    }

    func adoptVisibleWindow() {
        guard panel.isVisible, !expanded, windowTop != nil else { return }
        let lines = visualLines()
        guard lines.count > Self.compactLines else { return }
        let y = scroll.contentView.bounds.origin.y
        let nearest = lines.indices.min { abs(lines[$0].minY - y) < abs(lines[$1].minY - y) } ?? 0
        windowTop = min(nearest, lines.count - Self.compactLines)
        adopted = true
    }

    var textBoxInWindow: NSRect {
        scroll.convert(scroll.bounds, to: nil)
    }

    var pointerHeld: Bool {
        gate.held
    }

    enum Edge { case above, below }
    func edge(atWindowPoint point: NSPoint) -> Edge? {
        let box = textBoxInWindow
        if point.y > box.maxY {
            return .above
        }
        if point.y < box.minY {
            return .below
        }
        return nil
    }

    private func ghostLength(of buffer: Draft.Buffer) -> Int {
        guard !buffer.ghost.isEmpty else { return 0 }
        let lead = Draft.separator(after: buffer.characters[..<buffer.cursor], before: buffer.ghost)
        return ((lead + buffer.ghost) as NSString).length
    }

    private var offsetsCache: (characters: [Character], offsets: Draft.UTF16Offsets)?

    private func offsets(of buffer: Draft.Buffer) -> Draft.UTF16Offsets {
        if let offsetsCache, offsetsCache.characters == buffer.characters {
            return offsetsCache.offsets
        }
        let offsets = Draft.UTF16Offsets(buffer.characters)
        offsetsCache = (buffer.characters, offsets)
        return offsets
    }

    private func utf16Offset(ofCharacter index: Int, in buffer: Draft.Buffer) -> Int {
        let upTo = min(max(index, 0), buffer.count)
        let length = offsets(of: buffer)[upTo]
        return upTo > buffer.cursor ? length + ghostLength(of: buffer) : length
    }

    private func characterOffset(ofUTF16 offset: Int, in buffer: Draft.Buffer) -> Int {
        let offsets = offsets(of: buffer)
        let ghost = ghostLength(of: buffer)
        let beforeLength = offsets[buffer.cursor]
        var u = max(0, offset)
        if ghost > 0, u > beforeLength {
            u = u < beforeLength + ghost ? beforeLength : u - ghost
        }
        return min(buffer.count, offsets.character(atUTF16: min(u, offsets.total)))
    }

    func hit(atWindowPoint window: NSPoint) -> Draft.Pointer.Hit {
        guard let buffer = lastView?.buffer, let layout = textView.layoutManager,
              layout.numberOfGlyphs > 0
        else {
            return Draft.Pointer.Hit(at: 0)
        }
        let box = textBoxInWindow
        if window.y < box.minY, scroll.contentView.bounds.maxY >= textView.frame.height - 0.5 {
            return Draft.Pointer.Hit(at: buffer.count)
        }
        var point = textView.convert(NSPoint(x: window.x, y: min(max(window.y, box.minY + 1), box.maxY - 1)),
                                     from: nil)
        point.x -= textView.textContainerOrigin.x
        point.y -= textView.textContainerOrigin.y
        return hit(atContainerPoint: point, in: buffer)
    }

    private func hit(atContainerPoint point: NSPoint, in buffer: Draft.Buffer) -> Draft.Pointer.Hit {
        guard let layout = textView.layoutManager, let container = textView.textContainer,
              layout.numberOfGlyphs > 0
        else {
            return Draft.Pointer.Hit(at: 0)
        }
        let n = buffer.count
        let extra = layout.extraLineFragmentRect
        let lastLine = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
        if point.y >= (extra.height > 0 ? extra.minY : lastLine.maxY) {
            return Draft.Pointer.Hit(at: n)
        }
        var fraction: CGFloat = 0
        let offset = layout.characterIndex(for: point, in: container,
                                           fractionOfDistanceBetweenInsertionPoints: &fraction)
        let index = characterOffset(ofUTF16: offset, in: buffer)
        if index >= n || buffer.characters[index] == "\n" {
            return Draft.Pointer.Hit(at: min(index, n))
        }
        var insertion = fraction >= 0.5 ? index + 1 : index
        if insertion == index + 1, buffer.characters[index] == " ", buffer.ghost.isEmpty {
            let glyph = layout.glyphIndexForCharacter(at: offset)
            var fragment = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragment)
            if NSMaxRange(layout.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)) == offset + 1,
               index + 1 < n, buffer.characters[index + 1] != "\n"
            {
                insertion = index
            }
        }
        return Draft.Pointer.Hit(insertion: insertion, character: index)
    }

    func characterIndex(atWindowPoint point: NSPoint) -> Int {
        hit(atWindowPoint: point).insertion
    }

    func screenRects(for ranges: [NSRange]) -> [CGRect?] {
        guard panel.isVisible, let layout = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, let primary = Screens.primary
        else {
            return ranges.map { _ in nil }
        }
        return ranges.map { range in
            guard range.location + range.length <= storage.length, range.length > 0 else { return nil }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y
            let inWindow = textView.convert(rect, to: nil)
            let onScreen = panel.convertToScreen(inWindow)
            return CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY,
                          width: onScreen.width, height: onScreen.height)
        }
    }

    var quartzFrame: CGRect? {
        guard panel.isVisible, let primary = Screens.primary else { return nil }
        let frame = SoftShadow.inset(panel.frame)
        return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private var lastView: DraftView?

    func show(_ view: DraftView) {
        if root.onAppearance == nil {
            root.onAppearance = { [weak self] in
                guard let self, panel.isVisible, let last = lastView else { return }
                show(last)
            }
        }
        lastView = view
        if view.expanded != expanded {
            windowTop = nil
        }
        expanded = view.expanded
        let screen = ActivePolicy.presentationFrame
        let width = min(view.width ?? Self.readingWidth(for: view.role), screen.width - Self.margin * 2)
        let textWidth = width - Self.padX * 2

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        var settledAttributes = BarTheme.attributes(view.role, color: BarTheme.ink)
        settledAttributes[.paragraphStyle] = paragraph
        var ghostAttributes = BarTheme.attributes(view.role, color: BarTheme.secondaryColor)
        ghostAttributes[.paragraphStyle] = paragraph
        let before = String(view.buffer.characters[..<view.buffer.cursor])
        let after = String(view.buffer.characters[view.buffer.cursor...])
        let attributed = NSMutableAttributedString(string: before, attributes: settledAttributes)
        if !view.buffer.ghost.isEmpty {
            let lead = Draft.separator(after: view.buffer.characters[..<view.buffer.cursor],
                                       before: view.buffer.ghost)
            attributed.append(NSAttributedString(string: lead + view.buffer.ghost, attributes: ghostAttributes))
        }
        attributed.append(NSAttributedString(string: after, attributes: settledAttributes))
        let offsets = offsets(of: view.buffer)
        let drawable = { (range: Range<Int>) -> NSRange? in
            guard range.upperBound <= view.buffer.count,
                  view.buffer.ghost.isEmpty || range.upperBound <= view.buffer.cursor else { return nil }
            return offsets.range(range)
        }
        if let wet = view.wet, let range = drawable(wet) {
            attributed.addAttribute(.foregroundColor, value: Self.wetInk, range: range)
        }
        for revision in view.revised {
            guard let range = drawable(revision) else { continue }
            attributed.addAttributes([
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: BarTheme.secondaryColor,
            ], range: range)
        }
        if let selection = view.selection, !selection.isEmpty, view.buffer.ghost.isEmpty {
            attributed.addAttribute(.backgroundColor,
                                    value: BarTheme.inkAt(0.3),
                                    range: offsets.range(selection))
        }
        if view.buffer.ghost.isEmpty {
            let accent = BarTheme.attributes(.draftMarked, color: BarTheme.readableAccent)
            for target in view.findTargets where target < view.buffer.count {
                attributed.addAttributes(accent, range: offsets.range(target ..< target + 1))
            }
            for mark in view.editorMarks where mark.location + mark.length <= attributed.length {
                attributed.addAttributes([
                    .underlineStyle: NSUnderlineStyle.thick.rawValue,
                    .underlineColor: BarTheme.accent,
                ], range: mark)
            }
        }
        if view.editor != .insert, view.buffer.ghost.isEmpty,
           view.buffer.cursor < view.buffer.count,
           view.buffer.characters[view.buffer.cursor] != "\n"
        {
            attributed.addAttribute(.foregroundColor, value: Self.ground,
                                    range: offsets.range(view.buffer.cursor ..< view.buffer.cursor + 1))
        }
        textView.textStorage?.setAttributedString(attributed)
        textView.frame.size.width = textWidth
        textView.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 0
        let lineHeight = textView.layoutManager?.defaultLineHeight(for: view.role.font) ?? 22
        let chrome = Self.padTop + Self.footHeight + keysBand
        let maxTextHeight = max(lineHeight,
                                screen.height - view.standsAbove - Self.margin * 2 - chrome)

        let cursorUTF16 = offsets[view.buffer.cursor]
        let afterUTF16 = offsets.total - cursorUTF16
        let focus = view.buffer.ghost.isEmpty ? cursorUTF16 : attributed.length - afterUTF16
        var window: (top: CGFloat, height: CGFloat)?
        var whole = expanded
        var folded = false
        if !expanded, let layout = textView.layoutManager, layout.numberOfGlyphs > 0 {
            let lines = visualLines()
            let extra = layout.extraLineFragmentRect
            if lines.count > Self.compactLines {
                let focusLine: NSRect
                if !view.buffer.ghost.isEmpty || focus >= attributed.length {
                    if focus >= attributed.length, extra.height > 0 {
                        focusLine = extra
                    } else {
                        let glyph = layout.glyphIndexForCharacter(at: max(0, min(focus, attributed.length) - 1))
                        focusLine = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    }
                } else {
                    let glyph = layout.glyphIndexForCharacter(at: focus)
                    focusLine = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                }
                let end = lines.firstIndex { abs($0.minY - focusLine.minY) < 0.5 } ?? lines.count - 1
                let lowest = lines.count - Self.compactLines
                var top = end - (Self.compactLines - 1)
                if let held = windowTop, held <= lowest {
                    if adopted || (held ... held + Self.compactLines - 1).contains(end) {
                        top = held
                    } else if end < held {
                        top = end
                    }
                }
                top = min(max(0, top), lowest)
                let last = top + Self.compactLines - 1
                var cut = false
                if view.style == .standard, let selection = view.selection, view.buffer.ghost.isEmpty,
                   let range = drawable(selection), let container = textView.textContainer
                {
                    let selected = layout.boundingRect(
                        forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container,
                    )
                    cut = selected.minY < lines[top].minY - 0.5 || selected.maxY > lines[last].maxY + 0.5
                }
                if cut {
                    whole = true
                    folded = true
                } else {
                    window = (lines[top].minY, min(maxTextHeight, lines[last].maxY - lines[top].minY))
                    windowTop = top
                    folded = true
                }
            }
        }
        if !folded {
            windowTop = nil
        }
        adopted = false
        let floor = lineHeight
        let textHeight = window?.height ?? (whole
            ? min(maxTextHeight, max(floor, used + lineHeight * 0.4))
            : min(maxTextHeight, max(floor, used)))
        scroll.hasVerticalScroller = whole && used > maxTextHeight

        let height = (chrome + textHeight).rounded(.up)
        let frame = NSRect(x: (screen.midX - width / 2).rounded(),
                           y: screen.minY + Self.margin + view.standsAbove,
                           width: width, height: height)

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let outset = SoftShadow.outset(frame)
        target = frame
        if panel.frame != outset {
            panel.setFrame(outset, display: false)
        }
        root.frame = SoftShadow.inset(NSRect(origin: .zero, size: outset.size))
        backdrop?.frame = root.bounds
        voiceLight.frame = root.bounds

        let centerY = (Self.footHeight / 2).rounded()
        func place(_ v: NSView, x: CGFloat, width w: CGFloat, height h: CGFloat) {
            let top = (centerY + h / 2).rounded()
            v.frame = NSRect(x: x.rounded(), y: top - h.rounded(), width: w, height: h.rounded())
        }
        func placeText(_ field: NSTextField, x: CGFloat, width w: CGFloat) {
            let natural = field.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                    height: CGFloat.greatestFiniteMagnitude)).height
            place(field, x: x, width: w, height: natural)
        }
        var x = Self.padX
        if let card = view.card {
            registerIcon.image = card.icon ?? Self.copiedIcon
            registerIcon.contentTintColor = card.icon == nil ? BarTheme.secondaryColor : nil
            registerName.stringValue = card.name
        } else if let destination = view.destination {
            registerIcon.image = destination.icon
            registerIcon.contentTintColor = nil
            registerName.stringValue = destination.name
        } else {
            registerIcon.image = Self.copiedIcon
            registerIcon.contentTintColor = BarTheme.secondaryColor
            registerName.stringValue = "Clipboard"
        }
        place(registerIcon, x: x, width: BarTheme.symbolSize, height: BarTheme.symbolSize)
        x += BarTheme.symbolSize + Grid.close
        registerName.sizeToFit()
        placeText(registerName, x: x, width: min(registerName.frame.width, 240))
        x += registerName.frame.width + Grid.group

        var trailing = width - Self.padX

        let noMic = view.card != nil
        let wanted = Self.micWanted(view) && !noMic
        if case .listening = view.speech, wanted {
            light = .live
        } else {
            light = wanted ? .waiting : .off
        }
        setLevel(view.level)

        let systemTitle = "System" + (view.systemInput.map { " (\($0))" } ?? "")
        let choices = [InputMenu.Choice(title: systemTitle, device: nil)]
            + view.inputs.map { InputMenu.Choice(title: $0, device: $0) }
        let chosenIndex = view.chosenInput.flatMap { view.inputs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        if choices != inputChoices || chosenIndex != inputChosen {
            inputChoices = choices
            inputChosen = chosenIndex
            inputMenu.hide()
        }
        inputButton.title = choices[chosenIndex].title
        inputButton.isHidden = noMic || !view.micOn
        if inputButton.isHidden {
            inputMenu.hide()
        }
        let buttonWidth = min(inputButton.naturalWidth, max(Self.leastInputWidth, trailing - x - Grid.close))
        if !inputButton.isHidden {
            place(inputButton, x: trailing - buttonWidth, width: buttonWidth, height: BarTheme.minTarget)
            trailing -= buttonWidth + Grid.close
        }

        registerNote.stringValue = view.card?.detail ?? Self.note(for: view)
        registerNote.isHidden = registerNote.stringValue.isEmpty
        registerNote.sizeToFit()
        placeText(registerNote, x: x, width: max(0, min(registerNote.frame.width, trailing - x)))

        scroll.frame = NSRect(x: Self.padX, y: Self.footHeight + keysBand,
                              width: textWidth, height: textHeight)
        textMargin.frame = NSRect(x: 0, y: scroll.frame.minY,
                                  width: root.bounds.width, height: max(0, root.bounds.height - scroll.frame.minY))
        textView.frame = NSRect(x: 0, y: 0, width: textWidth, height: max(textHeight, used))
        if let window {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: window.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else if used > textHeight {
            textView.scrollRangeToVisible(NSRange(location: min(focus, attributed.length), length: 0))
        } else {
            scroll.contentView.scroll(to: .zero)
        }

        caret.isHidden = view.style == .standard && view.selection?.isEmpty == false
            && view.buffer.ghost.isEmpty
        if let layout = textView.layoutManager, let container = textView.textContainer {
            let glyph = layout.glyphIndexForCharacter(at: min(cursorUTF16, max(0, attributed.length)))
            let block = view.editor != .insert
            let bar = BarTheme.draftBarWidth
            var rect: NSRect
            if attributed.length == 0 {
                rect = NSRect(x: 0, y: 0, width: block ? Self.spaceWidth : bar, height: lineHeight)
            } else if cursorUTF16 >= attributed.length {
                let last = layout.lineFragmentRect(forGlyphAt: max(0, glyph - 1), effectiveRange: nil)
                let lastLoc = layout.location(forGlyphAt: max(0, glyph - 1))
                let lastWidth = layout.boundingRect(forGlyphRange: NSRange(location: max(0, glyph - 1), length: 1), in: container).width
                let endsWithNewline = attributed.string.hasSuffix("\n")
                rect = endsWithNewline
                    ? NSRect(x: 0, y: last.maxY, width: block ? Self.spaceWidth : bar, height: lineHeight)
                    : NSRect(x: lastLoc.x + lastWidth, y: last.minY, width: block ? Self.spaceWidth : bar, height: last.height)
            } else {
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let loc = layout.location(forGlyphAt: glyph)
                let glyphWidth = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).width
                let underCursor: Character = view.buffer.cursor < view.buffer.count
                    ? view.buffer.characters[view.buffer.cursor] : " "
                let width = block ? (underCursor == "\n" ? Self.spaceWidth : max(1, glyphWidth)) : bar
                rect = NSRect(x: loc.x, y: line.minY, width: width, height: line.height)
            }
            let converted = textView.convert(rect, to: root)
            caret.frame = converted.insetBy(dx: 0, dy: 1)
            caret.layer?.cornerRadius = block ? BarTheme.markRadius : BarTheme.hairlineRadius(width: bar)
            // Resolve in the panel's appearance: a dynamic colour turned into a CGColor off the draw pass takes the wrong one.
            caret.layer?.backgroundColor = Ceramic.resolved(block ? BarTheme.ink : BarTheme.readableAccent,
                                                            in: root)
        }

        placeKeys(width: width)

        CATransaction.commit()
        NSAnimationContext.endGrouping()

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        gate.start()
    }

    private var keysBand: CGFloat {
        guard keysShown, let keysView else { return 0 }
        return Self.keysAbove + keysView.frame.height
    }

    private func placeKeys(width: CGFloat) {
        guard let keysView, keysShown else { return }
        let available = max(0, width - Self.padX * 2)
        keysView.frame = NSRect(x: Self.padX, y: Self.footHeight,
                                width: min(keysView.fittingSize.width, available),
                                height: keysView.frame.height)
    }

    func toggleKeys(_ sections: [CheatSheet.Section]) {
        if keysShown {
            hideKeys()
        } else {
            showKeys(sections)
        }
    }

    package func showKeys(_ sections: [CheatSheet.Section]) {
        guard panel.isVisible, let last = lastView, !keysShown else { return }
        keysView?.removeFromSuperview()
        let columns = CheatSheet.columns(sections)
        // Stack views default to constraints; a frame-placed stack is zeroed by the first layout pass without this.
        columns.translatesAutoresizingMaskIntoConstraints = true
        columns.frame = NSRect(x: Self.padX, y: Self.footHeight,
                               width: columns.fittingSize.width,
                               height: columns.fittingSize.height)
        columns.autoresizingMask = [.maxYMargin]
        root.addSubview(columns)
        keysView = columns
        keysShown = true
        show(last)
    }

    func hideKeys() {
        guard keysShown, let last = lastView else { return }
        keysShown = false
        keysView?.removeFromSuperview()
        keysView = nil
        show(last)
    }

    private enum Light { case off, waiting, live }
    private var light = Light.off

    func setLevel(_ level: Float) {
        switch light {
        case .off: voiceLight.show(.off)
        case .waiting: voiceLight.show(.waiting)
        case .live: voiceLight.show(.listening(level))
        }
    }

    static func micWanted(_ view: DraftView) -> Bool {
        guard view.micOn else { return false }
        if view.mode == .insert {
            return true
        }
        if let selection = view.selection, !selection.isEmpty, case .visual = view.editor {
            return true
        }
        return false
    }

    static func note(for view: DraftView) -> String {
        if view.finishing {
            return "finishing"
        }
        switch view.speech {
        case .denied: return "microphone not allowed, lode . opens Settings"
        case .unavailable: return "no speech recognizer for this language, typing only"
        case let .failed(why): return view.retrying ? "\(why), trying again" : why
        case .wedged: return "the audio system is not answering, lode . asks again"
        case .listening where micWanted(view) && view.silent:
            return "hearing nothing on \(view.input ?? "the microphone")"
        default: break
        }
        if view.style == .standard, view.selection?.isEmpty == false, micWanted(view),
           case .listening = view.speech
        {
            return "speak to replace the selection"
        }
        if view.replacing {
            return "replaces the selection"
        }
        switch view.speech {
        case let .preparing(progress):
            if let progress, progress > 0 {
                return "preparing speech \(Int(progress * 100))%"
            }
            return "preparing speech"
        default:
            return ""
        }
    }
}

#if DEBUG
    extension DraftPanel {
        func windowPoint(forCharacter index: Int, at fraction: CGFloat = 0.25) -> NSPoint {
            guard let buffer = lastView?.buffer, let layout = textView.layoutManager,
                  let container = textView.textContainer, layout.numberOfGlyphs > 0
            else {
                return textView.convert(NSPoint(x: 2, y: 8), to: nil)
            }
            let origin = textView.textContainerOrigin
            let extra = layout.extraLineFragmentRect
            var local: NSPoint
            if index >= buffer.count {
                if extra.height > 0 {
                    local = NSPoint(x: 2, y: extra.midY)
                } else {
                    let glyph = layout.numberOfGlyphs - 1
                    let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    local = NSPoint(x: rect.maxX + 3, y: rect.midY)
                }
            } else {
                let glyph = layout.glyphIndexForCharacter(at: utf16Offset(ofCharacter: index, in: buffer))
                let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let newline = buffer.characters[index] == "\n"
                local = NSPoint(x: newline ? rect.minX + 2 : rect.minX + max(1, rect.width) * fraction, y: rect.midY)
            }
            local.x += origin.x
            local.y += origin.y
            return textView.convert(local, to: nil)
        }
    }
#endif

#if DEBUG
    extension DraftPanel {
        fileprivate static func drying(_ which: String) -> DraftPanel {
            let panel = DraftPanel()
            let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app")
            let before = "The flex container has a gap of twelve but the cards still touch, so something is overriding it, probably the margin reset in globals.css. Check whether the card component sets its own margin."
            func frame(_ text: String, ghost: String = "", wet: Range<Int>? = nil, revised: [Range<Int>] = [],
                       level: Float = 0.5) -> DraftView
            {
                var buffer = Draft.Buffer(text: text)
                buffer.setCursor(buffer.count)
                if !ghost.isEmpty {
                    buffer.showGhost(ghost)
                }
                var view = DraftView(buffer: buffer, mode: .insert, editor: .insert,
                                     speech: .listening(input: "MacBook Pro Microphone"),
                                     input: "MacBook Pro Microphone", level: level,
                                     inputs: ["MacBook Pro Microphone"], systemInput: "MacBook Pro Microphone",
                                     micOn: true, destination: ("Terminal", icon), replacing: false)
                view.wet = wet
                view.revised = revised
                return view
            }
            let misheard = before + " If it does, remove it and use the gap, then rerun the bill."
            let heard = before + " If it does, remove it and use the gap, then rerun the build."
            let spoken = before.count ..< heard.count
            let spokenMisheard = before.count ..< misheard.count
            let word = (heard.count - "build.".count) ..< (heard.count - 1)
            switch which {
            case "wet":
                panel.show(frame(misheard, wet: spokenMisheard, level: 0.1))
            case "revised":
                panel.show(frame(heard, revised: [word], level: 0.1))
            default:
                let steps: [(Double, DraftView)] = [
                    (0.0, frame(before, ghost: "If it does", level: 0.6)),
                    (0.5, frame(before, ghost: "If it does, remove it and use", level: 0.7)),
                    (1.0, frame(before, ghost: "If it does, remove it and use the gap, then", level: 0.55)),
                    (1.5, frame(before, ghost: "If it does, remove it and use the gap, then rerun the bill", level: 0.6)),
                    (2.1, frame(misheard, wet: spokenMisheard, level: 0.05)),
                    (2.6, frame(heard, wet: spoken, revised: [word], level: 0.0)),
                    (3.2, frame(heard, revised: [word], level: 0.0)),
                ]
                panel.show(steps[0].1)
                for (at, view) in steps.dropFirst() {
                    onMain(after: .seconds(at + 1.5)) { panel.show(view) }
                }
            }
            return panel
        }

        package static func preview(_ variant: Int) -> DraftPanel {
            if let dry = ProcessInfo.processInfo.environment["DRY"], variant == 0 {
                return drying(dry)
            }
            if variant == 2 {
                let panel = DraftPanel()
                var buffer = Draft.Buffer()
                let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")
                buffer.settle("What does man gain by all the toil at which he toils under the sun?")
                buffer.settle("A generation goes, and a generation comes, but the earth remains forever.")
                buffer.settle("The sun rises, and the sun goes down,")
                buffer.showGhost("and hastens to the place where it rises")
                panel.show(DraftView(buffer: buffer, mode: .insert, editor: .insert,
                                     speech: .listening(input: "Cypress"),
                                     input: "Cypress", level: 0.55,
                                     inputs: ["Cypress", "MacBook Pro Microphone"],
                                     systemInput: "Cypress",
                                     micOn: true,
                                     destination: ("Notes", icon), replacing: false))
                return panel
            }
            let panel = DraftPanel()
            var buffer = Draft.Buffer()
            let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Messages.app")
            let inputs = ["MacBook Pro Microphone", "CalDigit Thunderbolt 3 Audio"]
            if variant == 0 {
                buffer.settle("Look at the inspector on the left. The flex container has a gap of twelve but the cards still touch, so something is overriding it, probably the margin reset in globals.css.")
                buffer.settle("Check whether the card component sets its own margin and if it does, remove it and use the gap instead.")
                buffer.type(" Run the migration for user_sessions")
                buffer.settle("and tail the log, then move the Asana card to the done column.")
                buffer.showGhost("and ping the channel")
                let waiting = ProcessInfo.processInfo.environment["WAIT"] == "1"
                if waiting {
                    buffer = Draft.Buffer()
                }
                if ProcessInfo.processInfo.environment["SELECT"] == "1" {
                    buffer.clearGhost()
                    buffer.select { for _ in 0 ..< 6 {
                        $0.moveWordLeft()
                    } }
                }
                let style: Draft.EditingStyle = ProcessInfo.processInfo.environment["STYLE"] == "vim" ? .vim : .standard
                panel.show(DraftView(buffer: buffer, mode: .insert, editor: .insert, selection: buffer.selection,
                                     speech: waiting ? nil : .listening(input: "MacBook Pro Microphone"),
                                     input: "MacBook Pro Microphone",
                                     level: Float(ProcessInfo.processInfo.environment["LEVEL"] ?? "") ?? 0.6,
                                     inputs: inputs, systemInput: "Cypress", chosenInput: "MacBook Pro Microphone",
                                     micOn: true,
                                     destination: ("Messages", icon), replacing: false, style: style))
                if ProcessInfo.processInfo.environment["MENU"] == "1" {
                    panel.toggleInputMenu()
                }
                if ProcessInfo.processInfo.environment["KEYS"] == "1" {
                    panel.showKeys(DraftPanel.draftSections(style: .standard, editor: .insert, card: false))
                }
            } else {
                buffer = Draft.Buffer(text: "The quick brown fox\njumps over the lazy dog.", cursor: 10)
                panel.show(DraftView(buffer: buffer, mode: .normal, speech: nil,
                                     inputs: inputs, systemInput: "Cypress",
                                     destination: ("Messages", icon), replacing: true, style: .vim))
            }
            return panel
        }
    }
#endif
