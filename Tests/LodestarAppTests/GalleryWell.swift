import AppKit
@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

enum GalleryWell {
    struct Cell {
        let caption: String
        let panel: KeyablePanel
        let root: NSView
        let focus: NSView?
    }

    private static func cell(_ caption: String, size: NSSize, look: GalleryLook,
                             _ build: (NSView) -> NSView?) -> Cell
    {
        let panel = KeyablePanel(contentRect: NSRect(origin: GalleryRender.away, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        DisplayScale.pin()
        DisplayScale.keepNative(panel)
        panel.appearance = NSAppearance(named: look.appearance)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = root
        panel.setContentSize(size)
        let focus = build(root)
        root.layoutSubtreeIfNeeded()
        if let focus {
            panel.makeFirstResponder(focus)
        }
        return Cell(caption: caption, panel: panel, root: root, focus: focus)
    }

    private static func end(of field: NSTextField) {
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    private static func bar(_ caption: String, text: String?, focused: Bool, look: GalleryLook) -> Cell {
        let size = NSSize(width: 560, height: BarTheme.inputHeight)
        let made = cell(caption, size: size, look: look) { root in
            let well = WellView()
            let field = InputField()
            field.setRole(.field)
            field.textColor = BarTheme.ink
            field.setPlaceholder("Search apps and windows")
            if let text {
                field.stringValue = text
            }
            field.translatesAutoresizingMaskIntoConstraints = false
            let symbol = GlyphView(.appsAndWindows, size: BarTheme.inputGlyph)
            symbol.contentTintColor = BarTheme.secondaryColor
            symbol.translatesAutoresizingMaskIntoConstraints = false
            well.hold(field)
            root.addSubview(well)
            root.addSubview(symbol)
            root.addSubview(field)
            NSLayoutConstraint.activate([
                well.topAnchor.constraint(equalTo: root.topAnchor),
                well.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                well.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                well.heightAnchor.constraint(equalToConstant: BarTheme.inputHeight),
                symbol.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.paneInset),
                symbol.centerYAnchor.constraint(equalTo: root.centerYAnchor),
                field.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: Grid.part),
                field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.paneInset),
                field.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            ])
            return focused ? field : nil
        }
        if let field = made.focus as? NSTextField {
            end(of: field)
        }
        return made
    }

    private static func field(_ caption: String, text: String?, focused: Bool, selected: Bool = false,
                              look: GalleryLook) -> Cell
    {
        let size = NSSize(width: 560, height: BarTheme.fieldHeight)
        let made = cell(caption, size: size, look: look) { root in
            let field = WellField(frame: .zero)
            field.setRole(.body)
            field.textColor = BarTheme.ink
            field.setPlaceholder("Search every setting")
            if let text {
                field.stringValue = text
            }
            root.addSubview(field)
            NSLayoutConstraint.activate([
                field.topAnchor.constraint(equalTo: root.topAnchor),
                field.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            return focused ? field : nil
        }
        if let field = made.focus as? NSTextField, !selected {
            end(of: field)
        }
        return made
    }

    private static func pair(look: GalleryLook) -> Cell {
        let size = NSSize(width: 560, height: BarTheme.fieldHeight * 2 + Grid.close)
        let made = cell("focused beside resting: the edge at twice its weight", size: size, look: look) { root in
            let resting = WellField(frame: .zero), focused = WellField(frame: .zero)
            for (field, text) in [(resting, "me@example.com"), (focused, "Lodestar")] {
                field.setRole(.body)
                field.textColor = BarTheme.ink
                field.stringValue = text
                root.addSubview(field)
                field.leadingAnchor.constraint(equalTo: root.leadingAnchor).isActive = true
                field.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
            }
            resting.topAnchor.constraint(equalTo: root.topAnchor).isActive = true
            focused.topAnchor.constraint(equalTo: resting.bottomAnchor, constant: Grid.close).isActive = true
            return focused
        }
        if let field = made.focus as? NSTextField {
            end(of: field)
        }
        return made
    }

    private static func note(look: GalleryLook) -> Cell {
        let size = NSSize(width: 560, height: 150)
        return cell("a note, 150 tall: the words 12 in, the caret in them", size: size, look: look) { root in
            let well = NoteWell(height: 150)
            well.text.isRichText = false
            well.text.setRole(.body)
            well.text.textColor = BarTheme.ink
            well.text.string = "The launcher opened on the wrong screen\nafter I unplugged the display."
            root.addSubview(well)
            NSLayoutConstraint.activate([
                well.topAnchor.constraint(equalTo: root.topAnchor),
                well.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                well.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            return well.text
        }
    }

    static func cells(look: GalleryLook) -> [Cell] {
        var cells = [
            bar("a bar's field, 60 tall, resting: its placeholder in the words' size", text: nil, focused: false, look: look),
            bar("a bar's field, typed: the caret and the deeper edge", text: "ma", focused: true, look: look),
            field("a field, 32 tall, empty: the placeholder, quiet ink", text: nil, focused: false, look: look),
            field("a field, typed: the caret, 1.5 wide, still", text: "clipboard", focused: true, look: look),
            field("a field, selected: ink at 30% behind the words", text: "clipboard", focused: true, selected: true,
                  look: look),
            pair(look: look),
            note(look: look),
        ]
        cells.insert(field("a field, empty and focused: the caret where the words will be", text: nil, focused: true,
                           look: look), at: 4)
        return cells
    }

    static func strip(look: GalleryLook) throws -> (images: [NSImage], keep: [AnyObject]) {
        let clips = [Clipboard.Clip(id: "p1", kind: .text, created: Date().addingTimeInterval(-180), sourceBundleID: nil,
                                    sourceAppName: nil, preview: "https://lodestar.vaccone.software", bytes: 34,
                                    nativeTypes: [], pinnedSlot: 1),
                     Clipboard.Clip(id: "p2", kind: .text, created: Date().addingTimeInterval(-180), sourceBundleID: nil,
                                    sourceAppName: nil, preview: "hello@example.com", bytes: 17,
                                    nativeTypes: [], pinnedSlot: 2)]
        let recents = [Clipboard.Clip(id: "r0", kind: .text, created: Date().addingTimeInterval(-12), sourceBundleID: nil,
                                      sourceAppName: nil, preview: "swift build -c release", bytes: 22,
                                      nativeTypes: [], pinnedSlot: nil)]
        let (view, keep) = try GalleryKeep.strip(look: look) {
            $0.show(recents: recents, pins: clips, thumbnail: { _ in nil }, band: .search("re"), selection: 0,
                    matches: 4, naming: .init(id: "p1", text: "Lodestar", selected: false))
        }
        let strip = try XCTUnwrap(keep.compactMap { $0 as? ClipboardStrip }.first)
        let rep = GalleryRender.bitmapBySiblings(of: view)
        let frames = try [XCTUnwrap(strip.bandFrame), XCTUnwrap(strip.shownFreePlaces.values.first).frame,
                          XCTUnwrap(strip.shownCards["p1"]).frame]
        return (frames.map { crop(rep, $0) }, keep)
    }

    static func crop(_ rep: NSBitmapImageRep, _ rect: NSRect) -> NSImage {
        let image = NSImage(size: rect.size)
        image.lockFocus()
        rep.draw(in: NSRect(origin: .zero, size: rect.size), from: rect, operation: .sourceOver, fraction: 1,
                 respectFlipped: false, hints: nil)
        image.unlockFocus()
        return image
    }

    static let size = NSSize(width: 1390, height: 840)

    static func sheet(look: GalleryLook) throws -> (NSWindow, [AnyObject]) {
        let cells = cells(look: look)
        let pictures = cells.map { cell in NSImage.picture(GalleryRender.bitmap(of: cell.root)) }
        let (cuts, stripKeep) = try strip(look: look)
        let cutCaptions = ["a band's field, 32 tall, 4 inside its band, which rounds at 12.4: Keep's search",
                           "an empty slot: the card's own radius", "a well inside the slab: naming a keepsake"]
        var items = zip(cells.map(\.caption), pictures).map { ($0, $1) }
        items += zip(cutCaptions, cuts).map { ($0, $1) }
        let window = GalleryHost.pane(size: size, look: look) { root in
            let columns = NSStackView()
            columns.orientation = .horizontal
            columns.alignment = .top
            columns.spacing = Grid.section
            columns.translatesAutoresizingMaskIntoConstraints = false
            let left = column(), right = column()
            let half = (items.count + 1) / 2
            for (offset, item) in items.enumerated() {
                let target = offset < half ? left : right
                target.addArrangedSubview(GalleryKeys.caption(item.0))
                let picture = NSImageView(image: item.1)
                picture.imageScaling = .scaleNone
                picture.translatesAutoresizingMaskIntoConstraints = false
                target.addArrangedSubview(picture)
                target.setCustomSpacing(Grid.section, after: picture)
            }
            columns.addArrangedSubview(left)
            columns.addArrangedSubview(right)
            root.addSubview(columns)
            NSLayoutConstraint.activate([
                columns.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Grid.section),
                columns.topAnchor.constraint(equalTo: root.topAnchor, constant: Grid.section),
            ])
        }
        return (window, [window] + cells.map(\.panel) + stripKeep)
    }

    private static func column() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        return stack
    }

    static var shots: [GalleryShot] {
        [GalleryShot(surface: "foundation", state: "well", looks: GalleryLook.all) { look in
            let (window, keep) = try sheet(look: look)
            window.contentView?.layoutSubtreeIfNeeded()
            return (window.contentView!, keep)
        }]
    }
}

private extension NSImage {
    static func picture(_ rep: NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
