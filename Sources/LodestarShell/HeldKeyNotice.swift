import AppKit
import LodestarCore
import LodestarWindows

package final class HeldKeyNotice {
    static let height = BarTheme.pillHeight
    static let inset = (height - KeySize.standard.height) / 2
    static let radius = BarTheme.controlRadius + inset
    static let keyGap = Grid.part

    private let panel = Ceramic.makePanel(level: .floating, takesKeys: false)
    private let root = NSView()
    private lazy var gate = PointerGate(panel: panel)
    private var onClick: (() -> Void)?
    private var leave: Task<Void, Never>?
    package var stays = false

    private(set) var words: String?
    private(set) var key: Key?

    package init() {
        root.wantsLayer = true
        panel.contentView = root
        root.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(click)))
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.button)
    }

    var isUp: Bool {
        panel.isVisible
    }

    package var standing: Bool {
        isUp && onClick != nil
    }

    package func show(_ holder: SecureInputNotice.Holder, onClick: @escaping () -> Void) {
        cancelLeave()
        self.onClick = onClick
        let sentence = SecureInputNotice.sentence(holder)
        draw(lit: false, sentence: sentence)
        root.setAccessibilityLabel(sentence + ". " + SecureInputNotice.way(holder))
        gate.enabled = true
    }

    package func keysBack() {
        cancelLeave()
        onClick = nil
        gate.enabled = false
        let sentence = SecureInputNotice.keysBack
        draw(lit: true, sentence: sentence)
        root.setAccessibilityLabel(sentence)
        guard !stays else { return }
        leave = onMain(after: .seconds(Readability.flashSeconds(for: sentence))) { [weak self] in self?.hide() }
    }

    package func hide() {
        cancelLeave()
        onClick = nil
        gate.enabled = false
        words = nil
        key = nil
        panel.orderOut(nil)
    }

    @objc func click() {
        guard standing else { return }
        onClick?()
    }

    private func cancelLeave() {
        leave?.cancel()
        leave = nil
    }

    private func draw(lit: Bool, sentence: String) {
        root.subviews.forEach { $0.removeFromSuperview() }
        let height = Self.height
        let surface = SoftShadow.object(radius: Self.radius)
        Ceramic.installPane(in: surface, cornerRadius: Self.radius)

        let cap = Key("lode", state: lit ? .lit : .quiet)
        cap.translatesAutoresizingMaskIntoConstraints = true
        cap.frame = NSRect(x: Self.inset, y: Self.inset, width: cap.width, height: KeySize.standard.height)
        surface.addSubview(cap)
        key = cap
        let x = cap.frame.maxX + Self.keyGap

        let line = BarTheme.label(sentence, role: .body)
        let lineSize = line.fittingSize
        line.frame = NSRect(x: x, y: ((height - lineSize.height) / 2).rounded(),
                            width: ceil(lineSize.width), height: lineSize.height)
        surface.addSubview(line)
        words = sentence

        let width = line.frame.maxX + Grid.group
        surface.frame = NSRect(x: SoftShadow.margin, y: SoftShadow.margin, width: width, height: height)
        root.addSubview(surface)
        Ceramic.frontEdges(in: surface)

        let visible = ActivePolicy.presentationFrame
        let row = NSRect(x: (visible.midX - width / 2).rounded(), y: visible.minY + ModePill.rise,
                         width: width, height: height)
        panel.setFrame(SoftShadow.outset(row), display: true)
        root.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.orderFrontRegardless()
        gate.update()
    }
}
