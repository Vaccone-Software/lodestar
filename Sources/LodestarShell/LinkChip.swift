import AppKit
import LodestarCore
import LodestarWindows
import Stoic

package final class LinkChip {
    static let life: TimeInterval = 60
    static let width: CGFloat = 330

    package var summon: (() -> Void)?
    package var onShown: () -> Void = {}
    package var suppressed: () -> Bool = { false }
    package var starNote: StarNote?

    private let panel = Ceramic.makePanel(level: .floating, takesKeys: false)
    private let root = NSView()
    private var expiry: Task<Void, Never>?

    package init() {
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        Movable.enable(panel)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
    }

    package var isUp: Bool {
        panel.isVisible
    }

    package func show(destination: String, icon: NSImage?) {
        guard !suppressed() else {
            Log.info("link-chip", ["held": "another surface holds the floor"])
            return
        }
        render(destination: destination, icon: icon)
        expiry?.cancel()
        expiry = onMain(after: .seconds(Self.life), clock: Ambient.current.livenessClock) { [weak self] in
            self?.hide()
        }
    }

    package func take() -> Bool {
        guard isUp else { return false }
        hide()
        summon?()
        return true
    }

    package func dismiss() -> Bool {
        guard isUp else { return false }
        hide()
        return true
    }

    package func hide() {
        expiry?.cancel()
        expiry = nil
        starNote?.surfaceHidden(panel)
        panel.orderOut(nil)
    }

    private func render(destination: String, icon: NSImage?) {
        for view in root.subviews where view is NSStackView {
            view.removeFromSuperview()
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.tight
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(label("Link", role: .name,
                                       color: BarTheme.secondaryColor))

        let title = NSStackView()
        title.orientation = .horizontal
        title.alignment = .centerY
        title.spacing = Grid.close
        if let icon {
            let view = NSImageView(image: icon)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                view.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
            ])
            title.addArrangedSubview(view)
        }
        title.addArrangedSubview(label(destination, role: .emphasis,
                                       color: BarTheme.ink))
        stack.addArrangedSubview(title)

        stack.setCustomSpacing(Grid.close, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(Keycaps.line([
            .init(["lode"], "Go", double: true, action: { [weak self] in _ = self?.take() }),
            .init(["lode", "⌫"], "Dismiss", action: { [weak self] in _ = self?.dismiss() }),
        ]))

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Grid.group),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Grid.group),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Grid.group),
        ])
        root.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: stack.fittingSize.height + Grid.group * 2)
        let wasVisible = panel.isVisible
        Movable.place(panel, size: size) {
            let visible = ActivePolicy.presentationFrame
            return NSPoint(x: visible.maxX - size.width - Grid.section,
                           y: visible.maxY - size.height - Grid.section)
        }
        panel.orderFrontRegardless()
        starNote?.surfaceShown(panel, fresh: !wasVisible)
        if !wasVisible {
            onShown()
        }
    }

    private func label(_ text: String, role: BarTheme.Role,
                       color: NSColor) -> NSTextField
    {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }
}
