import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell
import LodestarWindows

package final class LettersBoard: NSObject, NSWindowDelegate {
    private let panel = KeyablePanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    private let root = NSView()
    private var content: NSView?
    private(set) var path: [String] = []
    var map: () -> StarMap = { StarMap(names: [:]) }
    var graph: () -> GraphNode = { GraphNode() }
    var choose: ([String]) -> Void = { _ in }

    override package init() {
        super.init()
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.delegate = self
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        panel.onKeyDown = { [weak self] event in
            guard let self, let key = Keys.name(for: Int64(event.keyCode)) else { return true }
            press(key)
            return true
        }
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    package func show() {
        path = []
        draw()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    package func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    package func press(_ key: String) {
        switch key {
        case "escape":
            hide()
        case "delete":
            guard !path.isEmpty else { return }
            path.removeLast()
            draw()
        case _ where StarMapView.isLetter(key):
            let letters = path + [key]
            if case .deeper = graph().resolve(letters) {
                path = letters
                draw()
            } else {
                hide()
                choose(letters)
            }
        default:
            break
        }
    }

    package func windowDidResignKey(_: Notification) {
        hide()
    }

    private static let listed = 4

    private var sentence: String {
        guard !path.isEmpty, case let .deeper(node) = graph().resolve(path) else { return "Press a letter to change it" }
        let keys = "[lode]" + path.map { "[\($0)]" }.joined()
        let leaves = node.leaves()
        let shown = leaves.prefix(Self.listed).map { leaf in
            leaf.chain.map { "[\($0)]" }.joined() + " " + StarMap.App(leaf.target, icon: nil).name
        }.joined(separator: "  ")
        let more = leaves.count > Self.listed ? "  and \(leaves.count - Self.listed) more" : ""
        return "\(keys) then \(shown)\(more)"
    }

    private func draw() {
        content?.removeFromSuperview()
        let board = StarMapView(map(), widest: ActivePolicy.presentationFrame.width - Grid.margin * 2, changing: true)
        board.onKey = { [weak self] in self?.press($0) }
        let words = Keycaps.sentence(sentence)
        let close = Keycaps.line((path.isEmpty ? [] : [Keycaps.Gesture(["⌫"], "Back")]) + [Keycaps.Gesture(["esc"], "Close")])
        let holder = NSView()
        for view in [board, words, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(view)
        }
        holder.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(holder)
        let inset = StarMapView.inset
        NSLayoutConstraint.activate([
            board.widthAnchor.constraint(equalToConstant: board.frame.width),
            board.heightAnchor.constraint(equalToConstant: board.frame.height),
            board.topAnchor.constraint(equalTo: holder.topAnchor),
            board.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            board.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            words.topAnchor.constraint(equalTo: board.bottomAnchor),
            words.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: inset),
            close.centerYAnchor.constraint(equalTo: words.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -inset),
            words.heightAnchor.constraint(equalTo: close.heightAnchor),
            close.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -Grid.group),
            holder.topAnchor.constraint(equalTo: root.topAnchor),
            holder.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        content = holder
        holder.layoutSubtreeIfNeeded()
        let size = holder.fittingSize
        let visible = ActivePolicy.presentationFrame
        panel.setPaneFrame(NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                                  width: size.width, height: size.height), display: true)
    }
}
