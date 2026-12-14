import AppKit

package final class BarKeys {
    private weak var root: NSView?
    private weak var rows: NSView?
    private var view: NSView?
    package private(set) var isShown = false

    package static let inset = BarTheme.fieldInset
    static let above: CGFloat = Grid.section

    package init() {}

    package func install(root: NSView, below rows: NSView) {
        self.root = root
        self.rows = rows
    }

    package var height: CGFloat {
        guard isShown, let view else { return 0 }
        return Self.above + view.fittingSize.height + Grid.section
    }

    @discardableResult
    package func show(_ sections: [CheatSheet.Section]) -> NSView? {
        guard let root, let rows else { return nil }
        view?.removeFromSuperview()
        let columns = CheatSheet.columns(sections)
        root.addSubview(columns)
        let trailing = columns.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Self.inset)
        trailing.priority = .init(999)
        NSLayoutConstraint.activate([
            trailing,
            columns.topAnchor.constraint(equalTo: rows.bottomAnchor, constant: Self.above),
            columns.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
        ])
        view = columns
        isShown = true
        return columns
    }

    @discardableResult
    package func hide() -> NSView? {
        guard isShown else { return nil }
        isShown = false
        let going = view
        view = nil
        return going
    }
}

package enum KeysSheet {
    package static func open(_ panel: NSPanel, to frame: NSRect, completion: () -> Void = {}) {
        panel.setFrame(frame, display: true)
        completion()
    }

    package static func close(_ panel: NSPanel, to frame: NSRect, removing view: NSView?, completion: () -> Void = {}) {
        view?.removeFromSuperview()
        panel.setFrame(frame, display: true)
        completion()
    }
}
