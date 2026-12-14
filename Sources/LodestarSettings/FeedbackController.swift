import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell
import LodestarWindows
import Stoic
#if DEBUG
    import StoicHTTP
#endif

package final class FeedbackController: NSObject, NSTextViewDelegate {
    private let panel = KeyablePanel(
        contentRect: BarTheme.unplaced,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true,
    )
    private let root = NSView()

    private let noteBox = NoteWell(height: FeedbackController.noteHeight)
    private var textView: WellText {
        noteBox.text
    }

    private let replyBox = RoomField(placeholder: "Your email, if you would like a reply")
    private var reply: NSTextField {
        replyBox.field
    }

    private let attach = AccentSwitch(frame: .zero)

    private enum Phase: Equatable {
        case writing
        case sending
        case sent(replying: Bool)
        case saved
    }

    private var phase: Phase = .writing
    private var status: String?
    private var lastNote: Feedback?
    private var copyOwed = false
    private var sending: Task<Void, Never>?

    private let queue: FeedbackQueue
    var pasteboard: NSPasteboard = .general
    var report: () -> String = { diagnoseReport() }

    private static let width: CGFloat = 520
    private static let inset = Grid.section
    private static let noteHeight: CGFloat = 150

    var isVisible: Bool {
        panel.isVisible
    }

    package init(queue: FeedbackQueue) {
        self.queue = queue
        super.init()
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        panel.onKeyDown = { [weak self] event in self?.key(event) ?? false }
        Movable.enable(panel)

        let text = Self.width - Self.inset * 2
        textView.isRichText = false
        textView.allowsUndo = true
        textView.setRole(.body)
        textView.textColor = BarTheme.ink
        textView.typingAttributes = BarTheme.attributes(.body, color: BarTheme.ink)
        textView.delegate = self
        textView.setAccessibilityLabel("Your note")
        noteBox.translatesAutoresizingMaskIntoConstraints = false
        noteBox.widthAnchor.constraint(equalToConstant: text).isActive = true

        replyBox.widthAnchor.constraint(equalToConstant: text).isActive = true
        attach.state = .off
        attach.setAccessibilityLabel("Include a diagnostic report")
    }

    package func show() {
        switch phase {
        case .sent, .saved: reset()
        default: break
        }
        let kept = status == Self.refusal || status == Self.unsaved
        if !kept {
            status = nil
        }
        if copyOwed {
            copyOwed = false
            if kept {
                copyNote()
            }
        }
        render()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
    }

    func close() {
        panel.close()
    }

    deinit { panel.close() }

    private func reset() {
        phase = .writing
        status = nil
        lastNote = nil
        copyOwed = false
        textView.string = ""
        reply.stringValue = ""
        attach.state = .off
    }

    private var note: Feedback {
        Feedback(message: textView.string, replyTo: reply.stringValue)
    }

    @objc private func closePressed() {
        reset()
        close()
    }

    @objc private func seeReportPressed() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Lodestar diagnostic report.txt")
        guard (try? report().write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        SystemEvents.open(file)
    }

    private func send() {
        guard phase == .writing else { return }
        var feedback = note
        if let problem = feedback.problem {
            status = problem.sentence
            render()
            return
        }
        if attach.state == .on {
            feedback.diagnostics = report()
        }
        phase = .sending
        status = nil
        lastNote = feedback
        render()
        let replying = !feedback.replyTo.trimmingCharacters(in: .whitespaces).isEmpty
        sending = Task { @MainActor [weak self, queue] in
            let submission = await queue.submit(feedback)
            self?.finish(submission, replying: replying)
        }
    }

    private func finish(_ submission: FeedbackQueue.Submission, replying: Bool) {
        switch submission {
        case .delivered:
            phase = .sent(replying: replying)
            status = nil
        case .queued:
            phase = .saved
            status = nil
        case .refused:
            copyWhereSeen()
            phase = .writing
            status = Self.refusal
        case .notSaved:
            copyWhereSeen()
            phase = .writing
            status = Self.unsaved
        }
        render()
        if phase == .writing, panel.isVisible {
            panel.makeFirstResponder(textView)
        }
    }

    private func copyWhereSeen() {
        if panel.isVisible {
            copyNote()
        } else {
            copyOwed = true
        }
    }

    private func copyNote() {
        guard let lastNote else { return }
        let board = pasteboard
        board.clearContents()
        board.setString(lastNote.clipboardCopy, forType: .string)
    }

    static let refusal = "The site would not take that note, so it is still here and on the clipboard. "
        + "Change it a little and try again."
    static let unsaved = "Lodestar could not save that note to send later, so it is still here and on the "
        + "clipboard. Try again in a moment."

    static let savedSentence = "Your note is saved and could not be sent just now. Lodestar will send it on "
        + "its own as soon as it can, even after a quit."

    private func key(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        switch (Keys.name(for: Int64(event.keyCode)), phase) {
        case ("escape", .sent), ("escape", .saved):
            closePressed()
            return true
        case ("escape", _):
            close()
            return true
        case ("return", .sent), ("return", .saved):
            closePressed()
            return true
        case ("c", .saved) where command:
            copyNote()
            return true
        case ("return", .writing) where command:
            send()
            return true
        default:
            return false
        }
    }

    package func textDidChange(_: Notification) {
        if status != nil {
            status = nil
            render()
        }
    }

    private func render() {
        for view in root.subviews where view is NSStackView {
            view.removeFromSuperview()
        }
        let text = Self.width - Self.inset * 2
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        switch phase {
        case .writing, .sending:
            stack.addArrangedSubview(roomTitle("Send feedback"))
            stack.addArrangedSubview(voice(
                "What works, what does not, or what you wish it did. It goes straight to the person who makes Lodestar.",
                width: text,
            ))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(noteBox)
            stack.addArrangedSubview(replyBox)
            stack.setCustomSpacing(Grid.group, after: replyBox)
            let attachRow = NSStackView()
            attachRow.orientation = .horizontal
            attachRow.alignment = .centerY
            attachRow.spacing = Grid.close
            attachRow.addArrangedSubview(attach)
            attachRow.addArrangedSubview(label("Include a diagnostic report", role: .body, color: BarTheme.ink))
            attachRow.addArrangedSubview(smallLink("See what it contains", action: #selector(seeReportPressed)))
            stack.addArrangedSubview(attachRow)
            stack.setCustomSpacing(Grid.tight, after: attachRow)
            stack.addArrangedSubview(wrapped(
                "Your displays, any settings problems and recent log lines. The log can name windows you had open.",
                role: .meta, color: BarTheme.secondaryColor, width: text,
            ))
            if let status {
                stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
                stack.addArrangedSubview(wrapped(status, role: .body, color: BarTheme.ink, width: text))
            }
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)

            let footer = NSStackView()
            footer.orientation = .horizontal
            footer.spacing = Grid.part
            let version = NSStackView(views: [KeyWords("Lodestar \(Lodestar.version) · macOS \(Feedback.macosVersion)")])
            version.alignment = .centerY
            footer.addArrangedSubview(LegendRow(version))
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            footer.addArrangedSubview(spacer)
            let sending = phase == .sending
            footer.addArrangedSubview(Keycaps.line([
                .init(["esc"], "Cancel", action: { [weak self] in self?.close() }, quiet: sending),
                .init(["⌘", "⏎"], sending ? "Sending" : "Send",
                      action: { [weak self] in self?.send() }, lit: true, quiet: sending),
            ]))
            footer.widthAnchor.constraint(equalToConstant: text).isActive = true
            stack.addArrangedSubview(footer)
            let editable = phase == .writing
            textView.isEditable = editable
            reply.isEditable = editable
            attach.isEnabled = editable
        case .saved:
            stack.addArrangedSubview(roomTitle("Saved"))
            stack.addArrangedSubview(voice(Self.savedSentence, width: text))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(Keycaps.line([
                .init(["⌘", "C"], "Copy note", action: { [weak self] in self?.copyNote() }, quiet: true),
                .init(["⏎"], "Close", action: { [weak self] in self?.closePressed() }, lit: true),
            ]))
        case let .sent(replying):
            stack.addArrangedSubview(roomTitle("Thank you"))
            stack.addArrangedSubview(voice(replying
                    ? "Your note arrived and will be read. Any reply goes to the address you gave."
                    : "Your note arrived and will be read.",
                width: text))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(Keycaps.line([
                .init(["⏎"], "Close", action: { [weak self] in self?.closePressed() }, lit: true),
            ]))
        }

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.inset),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.inset),
        ])
        root.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: stack.fittingSize.height + Self.inset * 2)
        let visible = ActivePolicy.presentationFrame
        let origin = panel.isVisible
            ? NSPoint(x: panel.paneFrame.minX, y: panel.paneFrame.maxY - size.height)
            : NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + Grid.margin)
        panel.setPaneFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func label(_ text: String, role: BarTheme.Role,
                       color: NSColor) -> NSTextField
    {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        return field
    }

    private func roomTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.setRole(.roomTitle)
        field.textColor = BarTheme.ink
        return field
    }

    private func voice(_ text: String, width: CGFloat) -> NSTextField {
        wrapped(text, role: .voice, color: BarTheme.secondaryColor, width: width)
    }

    private func wrapped(_ text: String, role: BarTheme.Role, color: NSColor, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.isSelectable = false
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return field
    }

    private func smallLink(_ title: String, action: Selector) -> NSButton {
        let button = HandButton(title: title, target: self, action: action)
        button.isBordered = false
        button.setRole(.meta)
        button.contentTintColor = BarTheme.secondaryColor
        return button
    }

    #if DEBUG
        func fill(message: String, replyTo: String = "", attachReport: Bool = false) {
            textView.textStorage?.setAttributedString(NSAttributedString(string: message,
                                                                         attributes: textView.typingAttributes))
            reply.stringValue = replyTo
            attach.state = attachReport ? .on : .off
        }

        func writeReply(note: String, reply typed: String) {
            fill(message: note, replyTo: typed)
            panel.makeFirstResponder(reply)
            reply.currentEditor()?.selectedRange = NSRange(location: (typed as NSString).length, length: 0)
        }

        func pressSend() {
            send()
        }

        func settled() async {
            await sending?.value
        }

        func pressCopy() {
            copyNote()
        }

        var shownStatus: String? {
            status
        }

        var isSent: Bool {
            if case .sent = phase {
                true
            } else {
                false
            }
        }

        var isSaved: Bool {
            phase == .saved
        }

        var isSending: Bool {
            phase == .sending
        }

        var noteText: String {
            textView.string
        }

        package static func preview(_ index: Int) -> FeedbackController {
            let transport = ScriptedTransport()
            transport.on(.post(Feedback.path, body: [], contentType: "application/json"),
                         respond: [index == 47 ? .json(#"{"ok":true}"#) : .status(503)])
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lodestar-feedback-preview-\(UUID().uuidString)", isDirectory: true)
            let controller = FeedbackController(queue: FeedbackQueue(
                directory: directory, client: Feedback.client(transport: transport),
            ))
            DispatchQueue.main.async {
                controller.show()
                guard index > 45 else { return }
                if index == 48 {
                    controller.writeReply(note: "The launcher opened on the wrong screen after I unplugged the display.",
                                          reply: "someone@exam")
                    return
                }
                controller.fill(message: "The launcher opened on the wrong screen after I unplugged the display.",
                                replyTo: index == 47 ? "someone@example.com" : "")
                controller.send()
            }
            return controller
        }
    #endif
}
