#if DEBUG
    import AppKit
    import LodestarCore
    import LodestarShell

    @available(macOS 26.0, *)
    enum SplitPreview {
        static let draftWidth: CGFloat = 720
        static var draftHeight: CGFloat = 168
        static var panelWidth: CGFloat = 240
        static var panelHeight: CGFloat = 168
        static var leftHeight: CGFloat = 168
        static var rightHeight: CGFloat = 168
        static let panelContentHeight: CGFloat = 168
        static let emergeThrough: CGFloat = 0.45
        static let openGap: CGFloat = 56
        static let spacing: CGFloat = 55

        private static var held: [NSWindow] = []

        static func run() {
            let env = ProcessInfo.processInfo.environment
            if let h = env["LODESTAR_DRAFT_H"].flatMap(Double.init) {
                draftHeight = CGFloat(h)
            }
            panelHeight = env["LODESTAR_PANEL_MATCH"] == "1" ? draftHeight : panelContentHeight
            let screen = NSScreen.main!.frame
            var width = panelWidth * 2 + openGap * 2 + draftWidth + 120
            var height = max(panelHeight, draftHeight) + 160
            let window = NSPanel(
                contentRect: NSRect(x: screen.midX - width / 2, y: screen.minY + 80,
                                    width: width, height: height),
                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered, defer: false,
            )
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .statusBar
            window.appearance = NSAppearance(named: .darkAqua)

            let root = NSView(frame: NSRect(origin: .zero, size: NSSize(width: width, height: height)))
            window.contentView = root

            let container = NSGlassEffectContainerView()
            container.frame = root.bounds
            container.autoresizingMask = [.width, .height]
            container.spacing = spacing
            let inner = NSView(frame: root.bounds)
            inner.autoresizingMask = [.width, .height]
            container.contentView = inner
            root.addSubview(container)

            let (left, leftKeys, leftSize) = glass(title: Self.insertTitle,
                                                   blurb: Self.insertBlurb, Self.draftSections)
            let (right, rightKeys, rightSize) = glass(title: Self.normalTitle,
                                                      blurb: Self.normalBlurb,
                                                      entry: Self.normalEntry, Self.editorSections)
            panelWidth = max(leftSize.width, rightSize.width)
            let level = env["LODESTAR_PANEL_EQUAL"] == "1"
            let tallest = max(leftSize.height, rightSize.height)
            leftHeight = level ? tallest : leftSize.height
            rightHeight = level ? tallest : rightSize.height
            if env["LODESTAR_PANEL_MATCH"] == "1" {
                leftHeight = draftHeight
                rightHeight = draftHeight
            }
            panelHeight = max(leftHeight, rightHeight)
            Log.info("split", ["panel": "\(Int(panelWidth))x\(Int(panelHeight))",
                               "draft": Int(draftHeight)])
            width = panelWidth * 2 + openGap * 2 + draftWidth + 120
            height = max(panelHeight, draftHeight) + 160
            window.setFrame(NSRect(x: screen.midX - width / 2, y: screen.minY + 80,
                                   width: width, height: height), display: false)
            root.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            container.frame = root.bounds
            inner.frame = root.bounds
            let middle = draftGlass()
            for view in [left, middle, right] {
                inner.addSubview(view)
            }

            func ease(_ t: CGFloat) -> CGFloat {
                var lo: CGFloat = 0, hi: CGFloat = 1, u: CGFloat = t
                func bez(_ a: CGFloat, _ b: CGFloat, _ s: CGFloat) -> CGFloat {
                    3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s
                }
                for _ in 0 ..< 20 {
                    u = (lo + hi) / 2
                    if bez(0.25, 0.25, u) < t {
                        lo = u
                    } else {
                        hi = u
                    }
                }
                return bez(0.1, 1, u)
            }

            func layout(_ progress: CGFloat) {
                let p = max(0, min(1, progress))
                let widen = ease(min(1, p / emergeThrough))
                let part = ease(max(0, (p - emergeThrough) / (1 - emergeThrough)))
                let gap = openGap * part
                let w = panelWidth * widen
                let floor: CGFloat = 60
                let midX = width / 2
                middle.frame = NSRect(x: midX - draftWidth / 2, y: floor,
                                      width: draftWidth, height: draftHeight)
                left.frame = NSRect(x: midX - draftWidth / 2 - gap - w, y: floor,
                                    width: w, height: leftHeight)
                right.frame = NSRect(x: midX + draftWidth / 2 + gap, y: floor,
                                     width: w, height: rightHeight)
                for panel in [left, right] {
                    panel.isHidden = w < BarTheme.surfaceRadius * 2
                }
                let shown = ease(max(0, min(1, (widen - 0.72) / 0.28)))
                leftKeys.alphaValue = shown
                rightKeys.alphaValue = shown
            }

            if let frozen = ProcessInfo.processInfo.environment["LODESTAR_SPLIT"],
               let progress = Double(frozen)
            {
                layout(CGFloat(progress))
            } else {
                layout(0)
                let grow = 0.30, shrink = 0.22, hold = 1.4
                let cycleLength = grow + hold + shrink + hold
                var t = 0.0
                Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
                    t += 1.0 / 60
                    let c = t.truncatingRemainder(dividingBy: cycleLength)
                    let progress: Double = if c < grow {
                        c / grow
                    } else if c < grow + hold {
                        1
                    } else if c < grow + hold + shrink {
                        1 - (c - grow - hold) / shrink
                    } else {
                        0
                    }
                    layout(CGFloat(progress))
                }
            }

            window.orderFrontRegardless()
            held.append(window)
        }

        static var veil: NSColor {
            NSColor.black.withAlphaComponent(0.92)
        }

        static let insertTitle = "Insert mode"
        static let insertBlurb = "Where you are now. Type, or speak, and it lands in the draft."
        static let draftSections: [CheatSheet.Section] = [
            .init(header: "Draft", rows: [
                GuideRow(key: "⏎", label: "Paste it where you came from"),
                GuideRow(key: "⇧⏎", label: "Start a new line"),
                GuideRow(key: "esc", label: "Stop typing, start editing"),
            ]),
            .init(header: "Dictation", rows: [
                GuideRow(keys: ["lode", "."], label: "Turn dictation on"),
                GuideRow(keys: ["lode", "⇧."], label: "Turn dictation off"),
            ]),
        ]

        static let normalTitle = "Normal mode"
        static let normalBlurb = "Every key is a command. Edit without reaching for the mouse."
        static let normalEntry: [GuideRow] = [
            GuideRow(key: "esc", label: "Get here from typing"),
            GuideRow(key: "i a", label: "Back to typing, before or after"),
        ]
        static let editorSections: [CheatSheet.Section] = [
            .init(header: "Move", rows: [
                GuideRow(key: "h j k l", label: "Left, down, up, right"),
                GuideRow(key: "w b", label: "Forward a word · back one"),
                GuideRow(key: "0 $", label: "Start of the line · end of it"),
                GuideRow(keys: ["g", "g"], label: "The very top · ⇧G the bottom"),
                GuideRow(key: "f t", label: "Onto · just before a letter"),
                GuideRow(key: "⇧F ⇧T", label: "The same, backwards"),
            ]),
            .init(header: "Change · a verb, then a move", rows: [
                GuideRow(key: "d", label: "Delete"),
                GuideRow(key: "c", label: "Change: deletes, then you type"),
                GuideRow(key: "y", label: "Copy · p pastes it back"),
                GuideRow(key: "x", label: "Delete one letter"),
                GuideRow(key: "u", label: "Undo"),
            ]),
            .init(header: "Inside and around · after a verb", rows: [
                GuideRow(key: "i a", label: "Inside it · around it"),
                GuideRow(key: "w", label: "The word under the cursor"),
                GuideRow(key: "q b", label: "Any quote · any bracket"),
            ]),
            .init(header: "Select", rows: [
                GuideRow(key: "v", label: "Then move, to select"),
                GuideRow(key: "⇧V", label: "Select whole lines"),
                GuideRow(key: "d c y", label: "Delete, change, copy it"),
            ]),
            .init(header: "Surround", rows: [
                GuideRow(keys: ["s", "a"], label: "Wrap in quotes or brackets"),
                GuideRow(keys: ["s", "d"], label: "Take the wrapping off"),
                GuideRow(keys: ["s", "r"], label: "Swap one for another"),
            ]),
        ]

        private static func glass(title: String, blurb: String,
                                  entry: [GuideRow] = [],
                                  _ sections: [CheatSheet.Section])
            -> (NSGlassEffectView, NSView, NSSize)
        {
            let view = NSGlassEffectView()
            view.cornerRadius = BarTheme.surfaceRadius
            view.tintColor = veil
            let host = NSView()
            host.wantsLayer = true
            host.autoresizingMask = [.width, .height]
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = Grid.section
            stack.translatesAutoresizingMaskIntoConstraints = false
            let name = NSTextField(labelWithString: title)
            name.setRole(.body)
            name.textColor = BarTheme.ink
            let line = NSTextField(wrappingLabelWithString: blurb)
            line.setRole(.body)
            line.textColor = BarTheme.secondaryColor
            line.preferredMaxLayoutWidth = 330
            stack.addArrangedSubview(name)
            stack.setCustomSpacing(Grid.part, after: name)
            stack.addArrangedSubview(line)
            if !entry.isEmpty {
                stack.addArrangedSubview(CheatSheet.columns([.init(header: "In and out", rows: entry)]))
            }
            for section in sections {
                stack.addArrangedSubview(CheatSheet.columns([section]))
            }
            host.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: BarKeys.inset),
                stack.topAnchor.constraint(equalTo: host.topAnchor, constant: BarKeys.inset),
            ])
            host.clipsToBounds = true
            view.contentView = host
            stack.layoutSubtreeIfNeeded()
            let fitting = stack.fittingSize
            let natural = NSSize(width: (fitting.width + BarKeys.inset * 2).rounded(.up),
                                 height: (fitting.height + BarKeys.inset * 2).rounded(.up))
            return (view, host, natural)
        }

        private static func draftGlass() -> NSGlassEffectView {
            let view = NSGlassEffectView()
            view.cornerRadius = BarTheme.surfaceRadius
            view.tintColor = veil
            let scrim = NSView()
            scrim.wantsLayer = true
            scrim.autoresizingMask = [.width, .height]
            let name = NSTextField(labelWithString: "Messages")
            name.setRole(.body)
            name.textColor = BarTheme.ink
            name.translatesAutoresizingMaskIntoConstraints = false
            let mode = NSTextField(labelWithString: "INSERT")
            mode.setRole(.heading)
            mode.textColor = BarTheme.secondaryColor
            mode.translatesAutoresizingMaskIntoConstraints = false
            let words = NSTextField(labelWithString:
                "Run the migration for user_sessions and tail the log, then move the\nAsana card to the done column, then let the team know it landed\nand check the dashboard once the backfill has caught up.")
            words.setRole(.draft)
            words.textColor = BarTheme.ink
            words.maximumNumberOfLines = 3
            words.translatesAutoresizingMaskIntoConstraints = false
            for v in [name, mode, words] {
                scrim.addSubview(v)
            }
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: scrim.leadingAnchor, constant: 22),
                name.topAnchor.constraint(equalTo: scrim.topAnchor, constant: 12),
                mode.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 14),
                mode.centerYAnchor.constraint(equalTo: name.centerYAnchor),
                words.leadingAnchor.constraint(equalTo: scrim.leadingAnchor, constant: 22),
                words.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 8),
            ])
            scrim.clipsToBounds = true
            view.contentView = scrim
            return view
        }
    }
#endif
