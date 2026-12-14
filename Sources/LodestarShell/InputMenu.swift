import AppKit
import LodestarCore
import LodestarWindows

package final class InputMenu {
    package struct Choice: Equatable {
        package let title: String
        let device: String?

        package init(title: String, device: String?) {
            self.title = title
            self.device = device
        }
    }

    private let panel = Ceramic.makePanel(level: .popUpMenu)
    private let root = NSView()
    private let gate: PointerGate
    private var rows: [InputMenuRow] = []
    private var monitors: [Any] = []
    package weak var owner: NSWindow?
    package var onChoose: ((String?) -> Void)?

    static let inset = BarTheme.lineInset
    static let rowHeight = BarTheme.lineHeight
    static let gap = Grid.part

    package init() {
        gate = SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        panel.becomesKeyOnlyIfNeeded = true
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    var titles: [String] {
        rows.map(\.choice.title)
    }

    var currentTitle: String? {
        rows.first(where: \.current)?.choice.title
    }

    var slabTitle: String? {
        rows.first(where: \.chosen)?.choice.title
    }

    var slabRows: [SlabRow] {
        rows
    }

    var frame: NSRect {
        SoftShadow.inset(panel.frame)
    }

    package func present(_ choices: [Choice], chosen: Int, beside glass: NSRect) {
        rows.forEach { $0.removeFromSuperview() }
        let widest = choices.map { BarTheme.width(of: $0.title, in: .body) }.max() ?? 0
        let width = (widest + Self.inset * 2 + InputMenuRow.padding * 2 + BarTheme.dotColumnWidth + Grid.part).rounded(.up)
        let height = Self.inset * 2 + Self.rowHeight * CGFloat(choices.count)
        rows = choices.enumerated().map { index, choice in
            let row = InputMenuRow(choice: choice, current: index == chosen)
            row.frame = NSRect(x: Self.inset, y: height - Self.inset - Self.rowHeight * CGFloat(index + 1),
                               width: width - Self.inset * 2, height: Self.rowHeight)
            row.onPick = { [weak self] in self?.pick(choice) }
            root.addSubview(row)
            return row
        }

        let visible = ActivePolicy.presentationFrame
        var card = NSRect(x: glass.maxX + Self.gap, y: glass.minY, width: width, height: height)
        if card.maxX > visible.maxX - Grid.close {
            card.origin.x = glass.minX - width - Self.gap
        }
        if card.minX < visible.minX + Grid.close {
            card.origin = NSPoint(x: glass.maxX - width, y: glass.maxY + Self.gap)
        }
        card.origin.x = min(max(card.minX, visible.minX + Grid.close), visible.maxX - Grid.close - width).rounded()
        card.origin.y = min(card.minY, visible.maxY - Grid.close - height).rounded()
        panel.setFrame(SoftShadow.outset(card), display: true)
        panel.orderFrontRegardless()
        gate.start()
        watchForClicksElsewhere()
    }

    package func hide() {
        guard panel.isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        gate.stop()
        panel.orderOut(nil)
    }

    func choose(_ title: String) {
        guard let row = rows.first(where: { $0.choice.title == title }) else { return }
        pick(row.choice)
    }

    private func pick(_ choice: Choice) {
        hide()
        onChoose?(choice.device)
    }

    private func watchForClicksElsewhere() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.hide()
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            guard let self else { return event }
            if event.window !== self.panel, event.window !== self.owner {
                self.hide()
            }
            return event
        }) {
            monitors.append(local)
        }
    }
}

package final class InputMenuRow: ListLine {
    let choice: InputMenu.Choice
    let current: Bool
    var onPick: (() -> Void)?
    static let padding = Grid.part

    init(choice: InputMenu.Choice, current: Bool) {
        self.choice = choice
        self.current = current
        super.init(frame: .zero)
        label.stringValue = choice.title
        setLead(DotColumn(marked: current))
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(choice.title)
        setAccessibilitySelected(current)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate],
                                       owner: self))
    }

    override package func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override package func mouseEntered(with _: NSEvent) {
        choose(true)
    }

    override package func mouseExited(with _: NSEvent) {
        choose(false)
    }

    override package func cursorUpdate(with _: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override package func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onPick?()
        }
    }

    override package func accessibilityPerformPress() -> Bool {
        onPick?(); return true
    }
}

package final class InputButton: NSView {
    private let label = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    package var onClick: (() -> Void)?

    static let chevronGap = Grid.tight

    package var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            setAccessibilityValue(newValue)
        }
    }

    override package init(frame: NSRect) {
        super.init(frame: frame)
        label.setRole(.meta)
        label.textColor = BarTheme.secondaryColor
        label.lineBreakMode = .byTruncatingTail
        chevron.image = NSImage.glyph(.choose, size: BarTheme.glyph) { BarTheme.secondaryColor }
        chevron.contentTintColor = BarTheme.secondaryColor
        addSubview(label)
        addSubview(chevron)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("Microphone input")
        toolTip = "The microphone the draft listens to"
    }

    required init?(coder _: NSCoder) {
        nil
    }

    package var naturalWidth: CGFloat {
        let text = label.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude,
                                             height: CGFloat.greatestFiniteMagnitude)).width
        return (text + Self.chevronGap + chevronSize.width + Grid.hair).rounded(.up)
    }

    private var chevronSize: NSSize {
        let size = chevron.image?.size ?? NSSize(width: Grid.close, height: Grid.part)
        return NSSize(width: min(size.width, Grid.close + Grid.hair), height: min(size.height, Grid.part))
    }

    override package func layout() {
        super.layout()
        let c = chevronSize
        chevron.frame = NSRect(x: bounds.width - c.width, y: ((bounds.height - c.height) / 2).rounded(),
                               width: c.width, height: c.height)
        let natural = label.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                height: CGFloat.greatestFiniteMagnitude)).height
        label.frame = NSRect(x: 0, y: ((bounds.height - natural) / 2).rounded(),
                             width: max(0, chevron.frame.minX - Self.chevronGap), height: natural)
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate],
                                       owner: self))
    }

    private func lit(_ on: Bool) {
        label.textColor = on ? BarTheme.ink : BarTheme.secondaryColor
        chevron.contentTintColor = label.textColor
    }

    override package func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override package func mouseEntered(with _: NSEvent) {
        lit(true)
    }

    override package func mouseExited(with _: NSEvent) {
        lit(false)
    }

    override package func cursorUpdate(with _: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override package func mouseDown(with _: NSEvent) {}
    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override package func accessibilityPerformPress() -> Bool {
        onClick?(); return true
    }
}
