import AppKit
import LodestarClipboard
import LodestarCore
import LodestarEngine
import LodestarShell
import LodestarWindows
import Stoic
import StoicTime
import UniformTypeIdentifiers

package final class ClipboardStrip {
    static let labels = Clipboard.recentLabels

    package enum Band {
        case none
        case search(String)
        case actions([Action])
        case save(name: String, offered: String, folder: String)
    }

    package struct Action {
        let key: String
        let label: String
        let symbol: Glyph
        var isDestructive = false
    }

    package enum Held: Equatable { case none, option, control, shift }

    package struct SourceMenu: Equatable {
        package struct Row: Equatable {
            let name: String
            let count: Int

            package init(name: String, count: Int) {
                self.name = name
                self.count = count
            }
        }

        var typed: String
        var rows: [Row]
        var selection: Int

        package init(typed: String, rows: [Row], selection: Int) {
            self.typed = typed
            self.rows = rows
            self.selection = selection
        }
    }

    package struct Naming: Equatable {
        let id: String
        var text: String
        var selected: Bool

        package init(id: String, text: String, selected: Bool) {
            self.id = id
            self.text = text
            self.selected = selected
        }
    }

    static let gap = Grid.part
    static let gutter = Grid.section
    static let minModule: CGFloat = 150
    static let maxModule: CGFloat = 196
    static let clipHeight: CGFloat = 150
    static let rise: [CGFloat] = [1.26, 1.17, 1.11, 1.06]
    static let barHeight = BarTheme.bandHeight
    static let margin = Grid.section
    static let topLine = BarTheme.topLine

    struct Layout: Equatable {
        var module: CGFloat
        var wideJ: Bool
        var places: [String: NSRect]
        var bar: NSRect

        var rowTop: CGFloat {
            places["j"]?.maxY ?? bar.minY
        }
    }

    static func layout(on place: Screens.Screen) -> Layout {
        layout(in: place.visibleFrame, middle: place.frame.midX)
    }

    static func layout(in screen: NSRect, middle: CGFloat? = nil) -> Layout {
        let middle = min(max(middle ?? screen.midX, screen.minX + margin), screen.maxX - margin)
        let usable = 2 * min(middle - screen.minX, screen.maxX - middle) - margin * 2
        var wide = true
        var module = (usable - 7 * gap - gutter) / 9
        if module < minModule {
            wide = false
            module = (usable - 6 * gap - gutter) / 8
        }
        module = floor(min(module, maxModule))
        let width = (wide ? 9 : 8) * module + (wide ? 7 : 6) * gap + gutter
        let left = floor(middle - width / 2)
        let barTop = floor(screen.minY + screen.height * topLine)
        let barBottom = barTop - barHeight
        let base = barBottom - gap - ceil(clipHeight * rise[0])

        var places: [String: NSRect] = [:]
        for (column, key) in ["a", "s", "d", "f"].enumerated() {
            let x = left + CGFloat(column) * (module + gap)
            places[key] = NSRect(x: x, y: base, width: module, height: clipHeight)
            let keepBottom = base + clipHeight + gap
            places["\(column + 1)"] = NSRect(x: x, y: keepBottom, width: module, height: barTop - keepBottom)
        }
        var x = left + 4 * module + 3 * gap + gutter
        for (step, key) in ["j", "k", "l", ";"].enumerated() {
            let w = step == 0 && wide ? module * 2 + gap : module
            let h = ceil(clipHeight * rise[step])
            places[key] = NSRect(x: x, y: base, width: w, height: h)
            x += w + gap
        }
        let j = places["j"]!, last = places[";"]!
        let bar = NSRect(x: j.minX, y: barBottom, width: last.maxX - j.minX, height: barHeight)
        return Layout(module: module, wideJ: wide, places: places, bar: bar)
    }

    private let panel: NSPanel
    private let root = NSView()

    private(set) var bandFrame: NSRect?
    private(set) var lastLayout: Layout?
    var isVisible: Bool {
        panel.isVisible
    }

    var castsWindowShadow: Bool {
        panel.hasShadow
    }

    private(set) var shownRecents: [Clipboard.Clip] = []
    private(set) var shownHeld: Held = .none
    private(set) var shownPins: [Int: Clipboard.Clip] = [:]
    private(set) var pinsHidden = false
    private(set) var shownBadges: [String: String] = [:]
    private(set) var shownSources: [String: String] = [:]
    private(set) var shownCaptions: [String: String] = [:]
    private(set) var shownSwatches: [String: String] = [:]
    private(set) var shownNotes: [String: [String]] = [:]
    private(set) var shownReadings: [String: String] = [:]
    private(set) var shownMasked: [String: String] = [:]
    private(set) var shownFiles: [String: [String]] = [:]
    private(set) var shownSheets: [String: Int] = [:]
    private(set) var shownQuiet: Set<String> = []
    private(set) var shownFills: [CardFill] = []
    private(set) var shownFreePlaces: [Int: NSView] = [:]
    private(set) var shownCards: [String: NSView] = [:]
    private(set) var shownKeys: [String: String] = [:]
    private(set) var shownNames: [Int: String] = [:]
    private(set) var shownSave: (name: String, offered: String, folder: String)?
    private(set) var shownActions: [String] = []
    var accessibleElements: [NSView] {
        (root.accessibilityChildren() as? [NSView]) ?? []
    }

    private(set) var shownCount: String?
    private(set) var shownSource: String?
    private(set) var shownBand: (plate: NSView, field: WellView)?
    private(set) var shownSourceField: WellView?
    private(set) var shownSourceRows: [String] = []
    var now: () -> Date = { Moment.now.date }
    var localZone: TimeZone = .current
    package var units = ClipQuantity.System.regional()

    var doorFloor: CGFloat {
        Self.doorFloor(in: ActivePolicy.presentationFrame)
    }

    static func doorFloor(in screen: NSRect) -> CGFloat {
        layout(in: screen).rowTop - screen.minY + gap
    }

    private static let pad = Grid.part
    private static let head = Grid.part
    private static let keyGap = Grid.hair
    private static let keyLine = BarTheme.keyHeight / 2 - Ceramic.Side.control / 2
    private static let cardSide = Ceramic.Side.row
    private static let foot = cardSide + Grid.section

    static func insideRadius(rung: CGFloat) -> CGFloat {
        BarTheme.nested(outer: BarTheme.surfaceRadius, inset: pad, rung: rung)
    }

    package init() {
        panel = Ceramic.makePanel(level: .statusBar)
        panel.ignoresMouseEvents = true
        panel.contentView = root
        panel.hasShadow = false
    }

    func hide() {
        panel.orderOut(nil)
        root.subviews.forEach { $0.removeFromSuperview() }
        shownCards = [:]
        shownFreePlaces = [:]
        shownBand = nil
        shownSourceField = nil
        shownFills = []
        if maskings.count > 128 {
            maskings.removeAll(keepingCapacity: false)
        }
    }

    package func show(recents: [Clipboard.Clip], pins: [Clipboard.Clip],
                      thumbnail: (String) -> NSImage?,
                      fileThumbnail: (String, Int) -> NSImage? = { _, _ in nil },
                      filesPresent: (String) -> [Bool]? = { _ in nil },
                      filePaths: @escaping (String) -> [URL]? = { _ in nil },
                      band: Band, selection: Int, actingOn: String? = nil,
                      pinsHidden: Bool = false, held: Held = .none,
                      source: String? = nil, matches: Int? = nil,
                      sourceMenu: SourceMenu? = nil, naming: Naming? = nil)
    {
        let query: String? = if case let .search(text) = band {
            text
        } else {
            nil
        }
        let place = ActivePolicy.presentationScreen
        let screen = place.visibleFrame
        let layout = Self.layout(on: place)
        let opening = !panel.isVisible
        lastLayout = layout
        self.pinsHidden = pinsHidden
        shownSave = nil
        shownActions = []
        shownBadges = [:]
        shownSources = [:]
        shownCaptions = [:]
        shownSwatches = [:]
        shownNotes = [:]
        shownReadings = [:]
        shownMasked = [:]
        shownFiles = [:]
        pathsOf = filePaths
        shownSheets = [:]
        shownQuiet = []
        shownFills = []
        shownFreePlaces = [:]
        shownCards = [:]
        shownKeys = [:]
        shownNames = [:]
        shownCount = nil
        shownSource = nil
        shownBand = nil
        shownSourceField = nil
        shownSourceRows = []
        bandFrame = nil

        shownHeld = held
        shownRecents = Array(recents.prefix(Self.labels.count))
        let chosenID: String? = sourceMenu != nil ? nil
            : naming?.id ?? actingOn ?? (shownRecents.indices.contains(query != nil ? selection : 0)
                ? shownRecents[query != nil ? selection : 0].id : nil)
        // Last wins, never uniqueKeysWithValues: a hand-edited index can put two clips in one place.
        shownPins = Dictionary(pins.compactMap { clip in
            clip.pinnedSlot.map { ($0, clip) }
        }, uniquingKeysWith: { _, second in second })

        root.subviews.forEach { $0.removeFromSuperview() }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if panel.frame != screen {
            panel.setFrame(screen, display: false)
        }
        root.frame = NSRect(origin: .zero, size: screen.size)
        let local = { (rect: NSRect) in rect.offsetBy(dx: -screen.minX, dy: -screen.minY) }

        var ranked: [NSView] = []
        for (rank, clip) in shownRecents.enumerated() {
            let label = Self.labels[rank]
            guard let place = layout.places[label] else { continue }
            let reading = held == .control ? readingText(clip) : nil
            let key = keyText(label: label, rank: rank, searching: query != nil,
                              held: held, hasReading: reading != nil, selection: selection)
            let chosen = clip.id == chosenID && naming?.id != clip.id
            let lit = key != nil && chosen && actingOn == nil && sourceMenu == nil
            let files = fileArt(for: clip, picture: fileThumbnail, present: filesPresent)
            let card = makeCard(clip: clip, key: key, lit: lit, size: place.size,
                                face: rank == 0 && layout.wideJ ? .title : .body,
                                reading: reading,
                                thumbnail: clip.kind == .image ? thumbnail(clip.id) : nil,
                                files: files, chosen: chosen)
            card.frame = local(place)
            card.setAccessibilityLabel(spoken(clip, rank: rank, label: label, files: files))
            root.addSubview(card)
            ranked.append(card)
        }

        if !pinsHidden {
            for slot in 1 ... Clipboard.pinSlots {
                guard let place = layout.places["\(slot)"] else { continue }
                let card: NSView
                if let clip = shownPins[slot] {
                    let reading = held == .control ? readingText(clip) : nil
                    let key = keepKey(slot: slot, searching: query != nil, held: held,
                                      hasReading: reading != nil)
                    card = makeKeepsake(clip: clip, slot: slot, key: key, size: place.size,
                                        reading: reading,
                                        thumbnail: clip.kind == .image ? thumbnail(clip.id)
                                            : clip.kind == .file ? fileThumbnail(clip.id, 0) : nil,
                                        naming: naming?.id == clip.id ? naming : nil,
                                        chosen: clip.id == chosenID)
                    card.setAccessibilityLabel("Keepsake \(slot), \(Clipboard.name(of: clip))")
                    ranked.append(card)
                } else {
                    card = makeFreePlace(slot: slot, size: place.size,
                                         wearsKey: query == nil && held != .control)
                }
                card.frame = local(place)
                root.addSubview(card)
            }

            switch band {
            case let .search(query):
                bandFrame = layout.bar
                addSearchBar(query: query, source: source, matches: matches,
                             shown: shownRecents.count, frame: local(layout.bar), holdsCaret: sourceMenu == nil)
            case let .save(name, offered, folder):
                bandFrame = layout.bar
                shownSave = (name, offered, folder)
                addSaveField(name: name, offered: offered, folder: folder, frame: local(layout.bar))
            case let .actions(actions):
                let size = actionSize(actions)
                addActionCard(actions, frame: local(actionFrame(for: actingOn, size: size,
                                                                layout: layout, screen: screen)))
            case .none:
                break
            }
            if let sourceMenu {
                addSourceMenu(sourceMenu, under: local(layout.bar))
            }
            if let naming, !shownPins.values.contains(where: { $0.id == naming.id }),
               let clip = recents.first(where: { $0.id == naming.id })
            {
                let size = NSSize(width: min(layout.bar.width, layout.module * 2 + Self.gap),
                                  height: layout.bar.height)
                let card = makeKeepsake(clip: clip, slot: 0, key: nil, size: size, reading: nil,
                                        thumbnail: nil, naming: naming, chosen: true)
                card.frame = local(NSRect(origin: layout.bar.origin, size: size))
                root.addSubview(card)
            }
        }

        root.setAccessibilityChildren(ranked + root.subviews.filter { !ranked.contains($0) && $0.isAccessibilityElement() })
        panel.setAccessibilityLabel("Keep")
        panel.orderFrontRegardless()
        CATransaction.commit()
        NSAnimationContext.endGrouping()

        if opening {
            let kept = shownPins.count
            NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
                .announcement: "Keep, \(shownRecents.count) clips, \(kept) keepsakes",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private(set) var shownBring: [Bring.Match] = []
    private(set) var shownBringSources: [String] = []

    func showBring(query: String, matches: [Bring.Match], total: Int, sources: [Bring.Source],
                   reading: Bool, source: String?, sourceMenu: SourceMenu?, held: Held = .none)
    {
        let place = ActivePolicy.presentationScreen
        let screen = place.visibleFrame
        let layout = Self.layout(on: place)
        let opening = !panel.isVisible
        lastLayout = layout
        shownHeld = held
        shownRecents = []
        shownPins = [:]
        shownCards = [:]
        shownKeys = [:]
        shownFills = []
        shownFreePlaces = [:]
        shownCount = nil
        shownSource = nil
        shownBand = nil
        shownSourceField = nil
        shownSourceRows = []
        bandFrame = layout.bar
        shownBring = Array(matches.prefix(Self.labels.count))
        shownBringSources = shownBring.map { sources.indices.contains($0.source) ? sources[$0.source].app : "" }
        root.subviews.forEach { $0.removeFromSuperview() }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if panel.frame != screen {
            panel.setFrame(screen, display: false)
        }
        root.frame = NSRect(origin: .zero, size: screen.size)
        let local = { (rect: NSRect) in rect.offsetBy(dx: -screen.minX, dy: -screen.minY) }

        var ranked: [NSView] = []
        for (rank, match) in shownBring.enumerated() {
            let label = Self.labels[rank]
            guard let place = layout.places[label] else { continue }
            let from = sources.indices.contains(match.source) ? sources[match.source] : nil
            let key = rank == 0 ? (held == .shift ? "⇧⏎" : "⏎")
                : (held == .shift ? "⌥⇧" : "⌥") + label.uppercased()
            let card = makeBringCard(match, from: from, key: key, lit: rank == 0, size: place.size,
                                     wholeLine: held == .shift,
                                     face: rank == 0 && layout.wideJ ? .title : .body)
            card.frame = local(place)
            card.setAccessibilityLabel(Caption.line(["\(label.uppercased()), match \(rank + 1)",
                                                     Self.spokenLine(match), from?.app, from?.window]))
            root.addSubview(card)
            ranked.append(card)
        }

        let count: String? = if (query as NSString).length < Bring.minimumQuery {
            nil
        } else if total == 0 {
            reading ? "Reading" : "No matches"
        } else {
            total > shownBring.count ? "\(shownBring.count) of \(total)" : "\(total) found"
        }
        addBar(query: query, placeholder: "Type what you saw in another window",
               count: count, source: source, frame: local(layout.bar), holdsCaret: sourceMenu == nil)
        if let sourceMenu {
            addSourceMenu(sourceMenu, under: local(layout.bar))
        }

        root.setAccessibilityChildren(ranked + root.subviews.filter { !ranked.contains($0) && $0.isAccessibilityElement() })
        panel.setAccessibilityLabel("Bring")
        panel.orderFrontRegardless()
        CATransaction.commit()
        NSAnimationContext.endGrouping()
        if opening {
            NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
                .announcement: "Bring, type what you saw in another window",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private func makeBringCard(_ match: Bring.Match, from: Bring.Source?, key: String, lit: Bool,
                               size: NSSize, wholeLine: Bool, face: BarTheme.Role) -> NSView
    {
        let card = surface(size: size, fill: .pane)
        let id = "bring-\(match.source)-\(match.hit.location)-\(match.line.hashValue)"
        shownCards[id] = card
        shownKeys[id] = key
        _ = addKey(key, lit: lit, to: card, height: size.height)
        let body = NSRect(x: Self.pad, y: Self.foot, width: size.width - Self.pad * 2,
                          height: size.height - Self.head - BarTheme.keyHeight - Self.keyGap - Self.foot)
        let text = Self.bringLine(match, face: face, wholeLine: wholeLine)
        let preview = NSTextField(wrappingLabelWithString: "")
        preview.lineBreakMode = .byWordWrapping
        let line = Self.lineHeight(of: face)
        preview.maximumNumberOfLines = max(1, Int(body.height / line))
        preview.cell?.truncatesLastVisibleLine = true
        preview.attributedStringValue = text
        preview.followLook()
        preview.frame = body
        card.addSubview(preview)

        let where_ = NSTextField(labelWithString: from?.window ?? "")
        where_.setRole(.meta)
        where_.textColor = BarTheme.secondaryColor
        where_.lineBreakMode = .byTruncatingTail
        let app = NSTextField(labelWithString: from?.app ?? "")
        app.setRole(.meta)
        app.textColor = BarTheme.secondaryColor
        app.sizeToFit()
        app.frame.origin = NSPoint(x: Self.pad, y: Self.cardSide + Grid.close)
        card.addSubview(app)
        where_.sizeToFit()
        let room = size.width - Self.pad - app.frame.maxX - Grid.close
        if room > 24, from?.window.isEmpty == false {
            let width = min(where_.frame.width, room)
            where_.frame = NSRect(x: size.width - Self.pad - width, y: Self.cardSide + Grid.close, width: width, height: where_.frame.height)
            card.addSubview(where_)
        }
        return card
    }

    static func bringLine(_ match: Bring.Match, face: BarTheme.Role, wholeLine: Bool) -> NSAttributedString {
        let line = match.line as NSString
        var start = 0
        if match.hit.location > 48 {
            start = match.hit.location - 32
            let space = line.range(of: " ", options: [], range: NSRange(location: start, length: match.hit.location - start))
            if space.location != NSNotFound {
                start = NSMaxRange(space)
            }
        }
        let lead = start > 0 ? "…" : ""
        let shift = (lead as NSString).length - start
        let out = NSMutableAttributedString(
            string: lead + line.substring(from: start),
            attributes: BarTheme.attributes(face, color: wholeLine ? BarTheme.ink : BarTheme.secondaryColor),
        )
        if !wholeLine {
            let token = NSIntersectionRange(match.token, NSRange(location: start, length: line.length - start))
            if token.length > 0 {
                out.addAttributes(BarTheme.attributes(face == .title ? .roomTitle : .emphasis, color: BarTheme.ink),
                                  range: NSRange(location: token.location + shift, length: token.length))
            }
        }
        for span in ClipSecret.spans(in: match.line).reversed() {
            let middle = NSRange(location: span.range.location + span.head,
                                 length: max(0, span.range.length - span.head - span.tail))
            let shown = NSIntersectionRange(middle, NSRange(location: start, length: line.length - start))
            guard shown.length > 0 else { continue }
            out.replaceCharacters(in: NSRange(location: shown.location + shift, length: shown.length),
                                  with: secretBar(role: face))
        }
        return out
    }

    static func spokenLine(_ match: Bring.Match) -> String {
        ClipSecret.masked(match.lineText)?.text.replacingOccurrences(of: ClipSecret.blocks, with: " hidden ")
            ?? match.lineText
    }

    private func keyText(label: String, rank: Int, searching: Bool, held: Held,
                         hasReading: Bool, selection: Int) -> String?
    {
        let bare = label.lowercased(), chord = label.uppercased()
        switch held {
        case .control: return hasReading ? "⌃" + chord : nil
        case .option: return searching ? "⌥" + chord : bare
        case .shift: return searching ? nil : "⇧" + chord
        case .none:
            if searching {
                return rank == selection ? "⏎" : "⌥" + chord
            }
            return bare
        }
    }

    private func keepKey(slot: Int, searching: Bool, held: Held, hasReading: Bool) -> String? {
        switch held {
        case .control: hasReading ? "⌃\(slot)" : nil
        case .option: searching ? "⌥\(slot)" : "\(slot)"
        case .shift: searching ? nil : "⇧\(slot)"
        case .none: searching ? "⌥\(slot)" : "\(slot)"
        }
    }

    private func readingText(_ clip: Clipboard.Clip) -> String? {
        if clip.pastesAsFiles {
            return pathsOf(clip.id).flatMap { $0.isEmpty ? nil : Clipboard.pathsOnCard($0) }
        }
        return Clipboard.reading(of: clip, units: units)
    }

    private var pathsOf: (String) -> [URL]? = { _ in nil }

    private func spoken(_ clip: Clipboard.Clip, rank: Int, label: String, files: FileArt?) -> String {
        let what: String = if clip.kind == .image {
            "Image"
        } else if clip.kind == .file {
            Clipboard.fileSpeech(of: clip, missing: Clipboard.allMissing(files?.present))
        } else {
            masked(clip)?.text ?? clip.preview
        }
        return Caption.line(["\(label.uppercased()), clip \(rank + 1)",
                             String(what.prefix(120)),
                             clip.sourceHost ?? clip.sourceAppName,
                             Clipboard.age(of: clip)])
    }

    private func surface(size: NSSize, fill: CardFill, stands: Bool = true,
                         rung: CGFloat = BarTheme.surfaceRadius) -> NSView
    {
        let radius = BarTheme.radius(rung, height: size.height)
        let card: NSView
        switch fill {
        case .well:
            card = WellView(cornerRadius: radius)
            card.translatesAutoresizingMaskIntoConstraints = true
        case .pane, .slab:
            let object = SoftShadow.object(radius: radius)
            Ceramic.installPane(in: object, cornerRadius: radius, fill: fill == .slab ? .slab : .pane,
                                side: stands ? Self.cardSide : 0)
            object.chosen = fill == .slab
            card = object
        }
        card.frame = NSRect(origin: .zero, size: size)
        if stands {
            shownFills.append(fill)
        }
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.button)
        return card
    }

    private func addKey(_ text: String, lit: Bool, to card: NSView, height: CGFloat) -> Key {
        let cap = Self.placedCap(text, at: NSPoint(x: Self.pad, y: height - BarTheme.keyHeight - Self.head))
        cap.lit = lit
        card.addSubview(cap)
        return cap
    }

    func makeCard(clip: Clipboard.Clip, key: String?, lit: Bool, size: NSSize,
                  face: BarTheme.Role = .body,
                  reading: String?,
                  thumbnail: NSImage?, files: FileArt? = nil, chosen: Bool) -> NSView
    {
        let card = surface(size: size, fill: chosen ? .slab : .pane)
        shownCards[clip.id] = card
        let width = size.width, height = size.height
        let line = height - Self.head - Self.keyLine
        var leading = Self.pad
        if let key {
            shownKeys[clip.id] = key
            leading = addKey(key, lit: lit, to: card, height: height).frame.maxX + Grid.close
        }
        if let items = clip.itemsLabel {
            let count = NSTextField(labelWithString: items)
            count.setRole(.meta, tabular: true)
            count.textColor = BarTheme.secondaryColor
            count.sizeToFit()
            count.frame.origin = NSPoint(x: leading, y: line - count.frame.height / 2)
            card.addSubview(count)
        }

        let body = NSRect(x: Self.pad, y: Self.foot, width: width - Self.pad * 2,
                          height: height - Self.head - BarTheme.keyHeight - Self.keyGap - Self.foot)
        if let reading {
            shownReadings[clip.id] = reading
            let label = NSTextField(wrappingLabelWithString: reading)
            label.setRole(.voice)
            label.textColor = BarTheme.ink
            label.maximumNumberOfLines = 3
            label.cell?.truncatesLastVisibleLine = true
            label.frame = body
            card.addSubview(label)
        } else if let color = clip.color {
            let text = clip.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            let other = text.hasPrefix("#") || text.lowercased().hasPrefix("0x") || !text.contains("(")
                ? color.rgb : color.hex
            let room = body.height - Self.voiceHeight * 2 - Self.noteGap - Self.bodyLine
            let note = addNote(voice: color.name, lines: room >= Self.metaHeight ? [other] : [],
                               swatch: color, for: clip.id, to: card, in: body)
            addPreview(clip, to: card, in: body, above: note)
            shownSwatches[clip.id] = color.hex
        } else if let time = clip.time {
            let moment = now()
            var read = time.note(local: localZone, now: moment)
            if Self.lineWidth(read.local) > body.width - Grid.tight {
                read = time.note(local: localZone, now: moment, compact: true)
            }
            let room = body.height - Self.previewHeight(shown(clip).string, width: body.width) - Self.noteGap
            let rows = max(1, Int((room - Self.voiceHeight - Grid.hair) / Self.metaHeight))
            let lines = Array(Self.pack([read.local] + read.zones, width: body.width).prefix(rows))
            let note = addNote(voice: read.voice, lines: lines, swatch: nil, for: clip.id,
                               to: card, in: body)
            addPreview(clip, to: card, in: body, above: note)
        } else if let read = clip.quantity?.note(into: units) {
            let note = addNote(voice: read.voice, lines: read.exact.map { [$0] } ?? [], swatch: nil, for: clip.id,
                               to: card, in: body)
            addPreview(clip, to: card, in: body, above: note)
        } else if let sum = clip.sum {
            let note = addNote(voice: sum.voice(), lines: [], swatch: nil, for: clip.id, to: card, in: body)
            addPreview(clip, to: card, in: body, above: note)
        } else if let files, clip.kind == .file {
            addFiles(clip, art: files, to: card, in: body)
        } else if let thumbnail {
            let view = NSImageView(image: thumbnail)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.frame = body
            card.addSubview(view)
        } else {
            addPreview(clip, to: card, in: body, above: nil, role: face)
        }

        let badge = Clipboard.lengthBadge(for: clip)
        if let badge {
            shownBadges[clip.id] = badge
        }
        var caption = Caption.line([badge, Clipboard.age(of: clip)])
        var showsSource = true
        if let files, clip.kind == .file {
            let age = Clipboard.age(of: clip)
            let missing = Clipboard.allMissing(files.present)
            let beside = width - Self.pad * 2 - Grid.close - Self.minimumSource
            caption = Clipboard.fileCaption(of: clip, age: age, missing: missing)
            if Self.lineWidth(caption) > beside {
                caption = Clipboard.fileCaption(of: clip, age: age, withKind: false, missing: missing)
                showsSource = Self.lineWidth(caption) <= beside
            }
        }
        shownCaptions[clip.id] = caption
        let age = NSTextField(labelWithString: caption)
        age.setRole(.meta, tabular: true)
        age.textColor = BarTheme.secondaryColor
        age.sizeToFit()
        age.frame.origin = NSPoint(x: width - age.frame.width - Self.pad, y: Self.cardSide + Grid.close)
        card.addSubview(age)
        if showsSource, let origin = clip.sourceHost ?? clip.sourceAppName {
            let source = NSTextField(labelWithString: origin)
            source.setRole(.meta)
            source.textColor = BarTheme.secondaryColor
            source.lineBreakMode = .byTruncatingTail
            source.sizeToFit()
            let room = age.frame.minX - Grid.close - Self.pad
            if clip.kind == .file, source.frame.width > room {
                return card
            }
            source.frame = NSRect(x: Self.pad, y: Self.cardSide + Grid.close, width: max(0, min(source.frame.width, room)),
                                  height: source.frame.height)
            card.addSubview(source)
            shownSources[clip.id] = origin
        }
        return card
    }

    struct FileArt {
        var pictures: [NSImage?]
        var present: [Bool]?
    }

    private func fileArt(for clip: Clipboard.Clip, picture: (String, Int) -> NSImage?,
                         present: (String) -> [Bool]?) -> FileArt?
    {
        guard clip.kind == .file else { return nil }
        let sheets = min(Clipboard.thumbnailedFiles, clip.itemCount)
        return FileArt(pictures: (0 ..< sheets).map { picture(clip.id, $0) }, present: present(clip.id))
    }

    static let sheet = NSSize(width: 50, height: 64)
    static let soloSheet = NSSize(width: 64, height: 84)
    static let cascadeStep = NSSize(width: Grid.group, height: Grid.close)

    static func cascadeSheets(count: Int, in body: NSRect) -> [NSRect] {
        (0 ..< max(0, count)).map { index in
            NSRect(x: body.minX + Grid.tight + cascadeStep.width * CGFloat(index),
                   y: body.minY + Grid.hair + cascadeStep.height * CGFloat(index),
                   width: sheet.width, height: sheet.height)
        }
    }

    static func soloSheetFrame(in body: NSRect) -> NSRect {
        NSRect(x: body.minX, y: body.minY + max(0, floor((body.height - soloSheet.height) / 2)),
               width: soloSheet.width, height: soloSheet.height)
    }

    private static var typeIcons: [String: NSImage] = [:]

    private static func icon(type identifier: String?, name: String?) -> NSImage {
        let type = identifier.flatMap { UTType($0) }
            ?? name.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) } ?? .data
        if let known = typeIcons[type.identifier] {
            return known
        }
        let icon = NSWorkspace.shared.icon(for: type)
        typeIcons[type.identifier] = icon
        return icon
    }

    private func makeSheet(frame: NSRect, picture: NSImage?, fact: Clipboard.FileFact?, name: String?,
                           in card: NSView) -> NSView
    {
        let sheet = SheetView(radius: Self.insideRadius(rung: BarTheme.markRadius))
        sheet.frame = frame
        let face = NSView(frame: sheet.bounds)
        face.wantsLayer = true
        Corners.round(face.layer, radius: Self.insideRadius(rung: BarTheme.markRadius))
        face.layer?.masksToBounds = true
        face.layer?.backgroundColor = Ceramic.resolved(BarTheme.sheet, in: card)
        let ownFace = fact?.pictured == true && picture != nil
        let image = picture ?? Self.icon(type: fact?.type, name: name)
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let art = CALayer()
            art.frame = ownFace ? face.bounds : face.bounds.insetBy(dx: Grid.close, dy: Grid.close)
            art.contents = cg
            art.contentsGravity = ownFace ? .resizeAspectFill : .resizeAspect
            art.masksToBounds = true
            face.layer?.addSublayer(art)
        }
        sheet.addSubview(face)
        return sheet
    }

    private func addFiles(_ clip: Clipboard.Clip, art: FileArt, to card: NSView, in body: NSRect) {
        let facts = clip.fileFacts ?? []
        let names = Clipboard.namesOnCard(of: clip)
        let count = clip.itemCount
        let missing = Clipboard.allMissing(art.present)
        var drawn: [NSView] = []

        if count > 1 {
            let sheets = Self.cascadeSheets(count: min(Clipboard.thumbnailedFiles, count), in: body)
            for index in sheets.indices.reversed() {
                drawn.append(makeSheet(frame: sheets[index], picture: art.pictures.indices.contains(index) ? art.pictures[index] : nil,
                                       fact: facts.indices.contains(index) ? facts[index] : nil,
                                       name: names.indices.contains(index) ? names[index] : nil, in: card))
            }
            let left = (sheets.last?.maxX ?? body.minX) + Grid.part
            let room = body.maxX - left
            var lines: [String] = []
            if room >= Self.minimumNamesBeside {
                var top = body.maxY - Grid.part
                for line in Clipboard.nameLines(names: names, total: count) {
                    let text = line.grey && Self.lineWidth(line.text) > room
                        ? Clipboard.moreLine(count - (Clipboard.fileCardNames - 1), short: true) : line.text
                    let label = NSTextField(labelWithString: text)
                    label.setRole(.meta)
                    label.textColor = line.grey ? BarTheme.secondaryColor : BarTheme.ink
                    label.lineBreakMode = .byTruncatingTail
                    label.sizeToFit()
                    top -= Self.metaHeight
                    label.frame = NSRect(x: left, y: top, width: min(label.frame.width, room), height: Self.metaHeight)
                    top -= Grid.hair
                    drawn.append(label)
                    lines.append(text)
                }
            }
            shownFiles[clip.id] = lines
            shownSheets[clip.id] = sheets.count
        } else {
            let frame = Self.soloSheetFrame(in: body)
            drawn.append(makeSheet(frame: frame, picture: art.pictures.first.flatMap(\.self), fact: facts.first,
                                   name: names.first, in: card))
            let left = frame.maxX + Grid.part
            let room = body.maxX - left
            var lines: [String] = []
            if room >= Self.minimumNames {
                var top = frame.maxY
                let title = NSTextField(wrappingLabelWithString: facts.first?.name ?? names.first ?? "")
                title.setRole(.name)
                title.textColor = BarTheme.ink
                title.lineBreakMode = .byWordWrapping
                title.maximumNumberOfLines = 2
                title.cell?.truncatesLastVisibleLine = true
                let height = ceil(title.sizeThatFits(NSSize(width: room, height: .greatestFiniteMagnitude)).height)
                let titleHeight = min(height, 2 * Self.metaHeight)
                top -= titleHeight
                title.frame = NSRect(x: left, y: top, width: room, height: titleHeight)
                drawn.append(title)
                lines.append(title.stringValue)
                for text in [facts.first?.folder, facts.first?.detail] {
                    guard let text, !text.isEmpty else { continue }
                    let label = NSTextField(labelWithString: text)
                    label.setRole(.meta)
                    label.textColor = BarTheme.secondaryColor
                    label.lineBreakMode = .byTruncatingTail
                    top -= Self.metaHeight + Grid.hair
                    label.frame = NSRect(x: left, y: top + Grid.hair, width: room, height: Self.metaHeight)
                    drawn.append(label)
                    lines.append(text)
                }
            }
            shownFiles[clip.id] = lines
            shownSheets[clip.id] = 1
        }

        let content = NSView(frame: body)
        for view in drawn {
            view.frame = view.frame.offsetBy(dx: -body.minX, dy: -body.minY)
            content.addSubview(view)
        }
        if missing {
            for case let words as NSTextField in drawn {
                words.textColor = BarTheme.secondaryColor
            }
            for case let key as Key in card.subviews {
                key.state = .quiet
            }
            shownQuiet.insert(clip.id)
        }
        card.addSubview(content)
    }

    private static let minimumNames: CGFloat = 40
    private static let minimumNamesBeside: CGFloat = 76
    private static let minimumSource: CGFloat = 40

    private func makeKeepsake(clip: Clipboard.Clip, slot: Int, key: String?, size: NSSize,
                              reading: String?, thumbnail: NSImage?, naming: Naming?,
                              chosen: Bool) -> NSView
    {
        let card = surface(size: size, fill: chosen || naming != nil ? .slab : .pane)
        shownCards[clip.id] = card
        let width = size.width, height = size.height
        var leading = Self.pad
        if let key {
            shownKeys[clip.id] = key
            leading = addKey(key, lit: false, to: card, height: height).frame.maxX + Grid.close
        }
        let line = height - Self.head - Self.keyLine

        let name = naming?.text ?? Clipboard.name(of: clip)
        shownNames[slot] = name
        let title = NSTextField(labelWithString: name)
        title.setRole(.body)
        title.textColor = BarTheme.ink
        title.lineBreakMode = .byTruncatingTail
        title.sizeToFit()
        if let naming {
            let centre = max(line, Self.cardSide + BarTheme.fieldHeight / 2 + Grid.hair)
            let well = addFieldWell(to: card, in: NSRect(x: leading, y: centre - BarTheme.fieldHeight / 2,
                                                         width: width - leading - Self.pad,
                                                         height: BarTheme.fieldHeight))
            let room = well.bounds.width - BarTheme.wordPadding * 2
            let glyphs = BarTheme.width(of: name, in: .body, night: !Tone.systemDark)
            title.lineBreakMode = naming.selected ? .byTruncatingTail : .byTruncatingHead
            title.frame = NSRect(x: BarTheme.wordPadding, y: (well.bounds.height - title.frame.height) / 2,
                                 width: room, height: title.frame.height)
            if naming.selected {
                let mark = NSView(frame: NSRect(x: title.frame.minX - Grid.hair, y: title.frame.minY,
                                                width: min(glyphs, room) + Grid.hair * 2, height: title.frame.height))
                mark.wantsLayer = true
                mark.layer?.cornerRadius = BarTheme.markRadius
                mark.layer?.backgroundColor = Ceramic.resolved(BarTheme.wash, in: card)
                well.addSubview(mark)
            }
            well.addSubview(title)
            if !naming.selected {
                addCaret(to: well, at: title.frame.minX + min(glyphs, room), role: .body)
            }
        } else {
            title.frame = NSRect(x: leading, y: line - title.frame.height / 2,
                                 width: min(title.frame.width, width - leading - Self.pad), height: title.frame.height)
            card.addSubview(title)
        }

        let body = NSRect(x: Self.pad, y: Self.cardSide + Self.head, width: width - Self.pad * 2,
                          height: height - Self.cardSide - Self.head * 2 - BarTheme.keyHeight - Self.keyGap)
        if let reading {
            shownReadings[clip.id] = reading
            let label = NSTextField(wrappingLabelWithString: reading)
            label.setRole(.voice)
            label.textColor = BarTheme.ink
            label.maximumNumberOfLines = 2
            label.cell?.truncatesLastVisibleLine = true
            label.frame = body
            card.addSubview(label)
        } else if let thumbnail {
            let view = NSImageView(image: thumbnail)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.frame = body
            card.addSubview(view)
        } else if body.height > 14 {
            let preview = NSTextField(wrappingLabelWithString: "")
            preview.setRole(.meta)
            preview.textColor = BarTheme.secondaryColor
            preview.lineBreakMode = .byWordWrapping
            preview.maximumNumberOfLines = max(1, Int(body.height / Self.metaHeight))
            preview.cell?.truncatesLastVisibleLine = true
            preview.attributedStringValue = shown(clip, role: .meta)
            preview.followLook()
            preview.frame = body
            card.addSubview(preview)
        }
        return card
    }

    private func makeFreePlace(slot: Int, size: NSSize, wearsKey: Bool) -> NSView {
        let card = surface(size: size, fill: .well)
        shownFreePlaces[slot] = card
        var leading = Self.pad
        if wearsKey {
            let cap = addKey("\(slot)", lit: false, to: card, height: size.height)
            cap.quiet = true
            leading = cap.frame.maxX + Grid.close
        }
        let label = NSTextField(labelWithString: "Keep here")
        label.setRole(.meta)
        label.textColor = BarTheme.secondaryColor
        label.sizeToFit()
        label.frame.origin = NSPoint(x: leading,
                                     y: size.height - Self.head - Self.keyLine - label.frame.height / 2)
        card.addSubview(label)
        card.setAccessibilityLabel("Keepsake \(slot), free")
        return card
    }

    private func addPreview(_ clip: Clipboard.Clip, to card: NSView, in body: NSRect, above note: CGFloat?,
                            role: BarTheme.Role = .body)
    {
        let preview = NSTextField(wrappingLabelWithString: "")
        preview.textColor = BarTheme.secondaryColor
        // Not .byTruncatingTail: on NSTextField it forces a single line whatever the line limit says.
        preview.lineBreakMode = .byWordWrapping
        let line = Self.lineHeight(of: role)
        preview.maximumNumberOfLines = max(1, Int(body.height / line))
        preview.cell?.truncatesLastVisibleLine = true
        preview.attributedStringValue = shown(clip, role: role)
        preview.followLook()
        var frame = body
        if let note {
            frame.origin.y = note + Self.noteGap
            frame.size.height = body.maxY - frame.minY
            preview.maximumNumberOfLines = max(1, Int(frame.height / Self.bodyLine))
        }
        preview.frame = frame
        card.addSubview(preview)
    }

    private func addNote(voice: String?, lines: [String], swatch color: ClipColor?, for id: String,
                         to card: NSView, in body: NSRect) -> CGFloat
    {
        var x = body.minX
        var drawn: [String] = []
        var labels: [NSTextField] = []
        let roomy = voice.map { Self.widestWord($0) <= body.width - Self.swatch - Grid.part } ?? true
        let swatchSide = roomy ? Self.swatch : Self.smallSwatch
        if color != nil {
            x += swatchSide + (roomy ? Grid.part : Grid.close)
        }
        let width = body.maxX - x
        if let voice {
            let label = NSTextField(wrappingLabelWithString: voice)
            label.setRole(.voice)
            label.textColor = BarTheme.secondaryColor
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
            label.frame.size = label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
            labels.append(label)
            drawn.append(voice)
        }
        for line in lines {
            let label = NSTextField(labelWithString: line)
            label.setRole(.meta)
            label.textColor = BarTheme.secondaryColor
            label.lineBreakMode = .byTruncatingTail
            label.sizeToFit()
            labels.append(label)
            drawn.append(line)
        }
        let exact = labels.dropFirst(voice == nil ? 0 : 1)
        let under = color != nil && exact.contains { $0.frame.width > width }
        for label in exact {
            label.frame.size.width = min(label.frame.width, under ? body.width : width)
        }
        var y = body.minY
        var voiceBottom = body.minY
        for (index, label) in labels.enumerated().reversed() {
            let isVoice = index == 0 && voice != nil
            if isVoice {
                voiceBottom = y
            }
            label.frame.origin = NSPoint(x: isVoice || !under ? x : body.minX, y: y)
            card.addSubview(label)
            y += label.frame.height + (index == 1 && voice != nil ? Grid.hair : 0)
        }
        var top = y
        if let color {
            let middle = ((under ? voiceBottom : body.minY) + y) / 2
            let floor = under ? voiceBottom : body.minY
            let swatch = NSView(frame: NSRect(x: body.minX, y: max(floor, middle - swatchSide / 2),
                                              width: swatchSide, height: swatchSide))
            swatch.wantsLayer = true
            swatch.layer?.cornerRadius = Self.insideRadius(rung: BarTheme.controlRadius)
            swatch.layer?.backgroundColor = NSColor(srgbRed: color.red, green: color.green, blue: color.blue,
                                                    alpha: color.alpha).cgColor
            swatch.layer?.borderWidth = 0.5
            swatch.layer?.borderColor = Ceramic.resolved(BarTheme.hairline)
            card.addSubview(swatch)
            top = max(top, swatch.frame.maxY)
        }
        shownNotes[id] = drawn
        return top
    }

    private static func lineWidth(_ text: String) -> CGFloat {
        BarTheme.width(of: text, in: .meta, tabular: true)
    }

    private static func widestWord(_ text: String) -> CGFloat {
        text.split(separator: " ").map {
            BarTheme.width(of: String($0), in: .voice) + Grid.tight
        }.max() ?? 0
    }

    private static func pack(_ parts: [String], width: CGFloat) -> [String] {
        func fits(_ text: String) -> Bool {
            let label = NSTextField(labelWithString: text)
            label.setRole(.meta)
            label.sizeToFit()
            return label.frame.width <= width
        }
        var lines: [String] = []
        for part in parts {
            if let last = lines.last, fits(Caption.line([last, part])) {
                lines[lines.count - 1] = Caption.line([last, part])
            } else {
                lines.append(part)
            }
        }
        return lines
    }

    private func shown(_ clip: Clipboard.Clip, role: BarTheme.Role = .body) -> NSAttributedString {
        let masked = masked(clip)
        let text = String((masked?.text ?? clip.preview).prefix(Clipboard.cardCharacters))
        let out = NSMutableAttributedString(string: text, attributes: BarTheme.attributes(role, color: BarTheme.secondaryColor))
        guard let masked else { return out }
        shownMasked[clip.id] = text
        let length = (text as NSString).length
        for range in masked.blocks.reversed() where range.location < length {
            let drawn = NSIntersectionRange(range, NSRange(location: 0, length: length))
            out.replaceCharacters(in: drawn, with: Self.secretBar(role: role))
        }
        return out
    }

    private static func secretBar(role: BarTheme.Role) -> NSAttributedString {
        let size = NSSize(width: Grid.margin, height: ceil(role.font.capHeight))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { rect in
            BarTheme.secondaryColor.setFill()
            let bar = rect.insetBy(dx: Grid.hair, dy: 0)
            let corner = BarTheme.radius(BarTheme.markRadius, height: bar.height)
            NSBezierPath(roundedRect: bar, xRadius: corner, yRadius: corner).fill()
            return true
        }
        attachment.bounds = NSRect(origin: .zero, size: size)
        let bar = NSMutableAttributedString(attachment: attachment)
        bar.addAttributes(BarTheme.attributes(role, color: BarTheme.secondaryColor),
                          range: NSRange(location: 0, length: bar.length))
        return bar
    }

    private var maskings: [String: (preview: String, masked: ClipSecret.Masked?)] = [:]

    private func masked(_ clip: Clipboard.Clip) -> ClipSecret.Masked? {
        if let kept = maskings[clip.id], kept.preview == clip.preview {
            return kept.masked
        }
        let masked = clip.masked
        if maskings.count >= 128 {
            maskings.removeAll(keepingCapacity: true)
        }
        maskings[clip.id] = (clip.preview, masked)
        return masked
    }

    private static func previewHeight(_ text: String, width: CGFloat) -> CGFloat {
        let preview = NSTextField(wrappingLabelWithString: text)
        preview.setRole(.body)
        preview.lineBreakMode = .byWordWrapping
        preview.maximumNumberOfLines = 2
        return ceil(preview.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    private static let noteGap = Grid.close
    private static let placeShare: CGFloat = 0.4
    private static let swatch = BarTheme.rowHeight - Grid.close
    private static let smallSwatch = Grid.section
    private static var bodyLine: CGFloat {
        lineHeight(of: .body)
    }

    private static func lineHeight(of role: BarTheme.Role) -> CGFloat {
        let font = role.font
        return ceil(font.ascender - font.descender + font.leading)
    }

    private static var metaHeight: CGFloat {
        lineHeight(of: .meta)
    }

    private static var voiceHeight: CGFloat {
        ceil(BarTheme.Role.voice.font.ascender - BarTheme.Role.voice.font.descender) + Grid.hair
    }

    static func placedCap(_ text: String, at origin: NSPoint) -> Key {
        let cap = Keycaps.cap(text)
        cap.translatesAutoresizingMaskIntoConstraints = true
        cap.frame = NSRect(origin: origin, size: cap.frameSize)
        return cap
    }

    private func addFieldWell(to plate: NSView, in rect: NSRect, holdsCaret: Bool = true,
                              cornerRadius: CGFloat = BarTheme.controlRadius) -> WellView
    {
        let well = WellView(cornerRadius: cornerRadius)
        well.translatesAutoresizingMaskIntoConstraints = true
        well.frame = rect
        well.caretIsHere = holdsCaret
        plate.addSubview(well)
        return well
    }

    private func addCaret(to well: NSView, at x: CGFloat, role: BarTheme.Role) {
        let height = BarTheme.caretHeight(forPointSize: role.size)
        let caret = CaretMark(height: height)
        caret.frame.origin = NSPoint(x: x, y: (well.bounds.height - height) / 2)
        well.addSubview(caret)
    }

    private func addSearchBar(query: String, source: String?, matches: Int?, shown: Int, frame: NSRect,
                              holdsCaret: Bool)
    {
        let count = matches.map { $0 == 0 ? "No matches" : $0 > shown ? "\(shown) of \($0)" : "\($0) found" }
        addBar(query: query, placeholder: "Search clips", count: count, source: source, frame: frame,
               holdsCaret: holdsCaret)
    }

    private func addBar(query: String, placeholder: String, count countText: String?,
                        source: String?, frame: NSRect, holdsCaret: Bool)
    {
        let bar = surface(size: frame.size, fill: .pane, stands: false, rung: BarTheme.bandRadius)
        bar.frame = frame
        bar.setAccessibilityRole(.textField)
        bar.setAccessibilityLabel(placeholder)
        bar.setAccessibilityValue(query)
        let well = addFieldWell(to: bar, in: bar.bounds.insetBy(dx: BarTheme.bandInset, dy: BarTheme.bandInset),
                                holdsCaret: holdsCaret)
        shownBand = (bar, well)
        let width = well.bounds.width, height = well.bounds.height
        let chipKey = Self.placedCap("⇥", at: .zero)
        let name = NSTextField(labelWithString: source ?? "All apps")
        name.setRole(.meta)
        name.textColor = source == nil ? BarTheme.secondaryColor : BarTheme.ink
        name.sizeToFit()
        shownSource = name.stringValue
        name.frame.origin = NSPoint(x: width - BarTheme.wordPadding - name.frame.width,
                                    y: (height - name.frame.height) / 2)
        chipKey.frame.origin = NSPoint(x: name.frame.minX - Grid.close - chipKey.frame.width,
                                       y: (height - BarTheme.keyHeight) / 2)
        well.addSubview(chipKey)
        well.addSubview(name)

        var right = chipKey.frame.minX - Grid.group
        if let text = countText {
            shownCount = text
            let count = NSTextField(labelWithString: text)
            count.setRole(.meta, tabular: true)
            count.textColor = BarTheme.secondaryColor
            count.sizeToFit()
            count.frame.origin = NSPoint(x: right - count.frame.width, y: (height - count.frame.height) / 2)
            well.addSubview(count)
            right = count.frame.minX - Grid.group
        }

        let x = BarTheme.wordPadding
        let field = query.isEmpty
            ? NSTextField(labelWithAttributedString: BarTheme.placeholder(placeholder, role: .field))
            : NSTextField(labelWithString: query)
        if query.isEmpty {
            field.followLook()
        } else {
            field.setRole(.field); field.textColor = BarTheme.ink
        }
        field.lineBreakMode = .byTruncatingHead
        field.sizeToFit()
        field.frame = NSRect(x: x, y: (height - field.frame.height) / 2,
                             width: min(field.frame.width, max(0, right - x)), height: field.frame.height)
        well.addSubview(field)
        let glyphs = query.isEmpty ? 0 : BarTheme.width(of: query, in: .field)
        if holdsCaret {
            addCaret(to: well, at: x + min(glyphs, field.frame.width), role: .field)
        }
        root.addSubview(bar)
    }

    private func addSourceMenu(_ menu: SourceMenu, under bar: NSRect) {
        let rowHeight = BarTheme.lineHeight, fieldHeight = BarTheme.fieldHeight, width = Self.menuWidth
        let inset = BarTheme.lineInset
        let visible = 9
        let start = max(0, min(menu.selection - visible / 2, menu.rows.count - visible))
        let rows = Array(menu.rows.enumerated().dropFirst(start).prefix(visible))
        let ruled = rows.first?.offset == 0 && rows.count > 1
        let height = inset * 2 + fieldHeight + Grid.close + CGFloat(rows.count) * rowHeight + (ruled ? Self.ruleRoom : 0)
        let frame = NSRect(x: bar.maxX - width, y: bar.minY - Grid.close - height, width: width, height: height)
        let plate = surface(size: frame.size, fill: .pane, stands: false)
        plate.frame = frame
        plate.setAccessibilityRole(.list)
        plate.setAccessibilityLabel("Sources")

        var top = height - inset
        let fieldY = top - fieldHeight
        let well = addFieldWell(to: plate, in: NSRect(x: inset, y: fieldY,
                                                      width: width - inset * 2, height: fieldHeight),
                                cornerRadius: BarTheme.lineRadius)
        shownSourceField = well
        let typed = menu.typed.isEmpty
            ? NSTextField(labelWithAttributedString: BarTheme.placeholder("Search apps", role: .body))
            : NSTextField(labelWithString: menu.typed)
        if menu.typed.isEmpty {
            typed.followLook()
        } else {
            typed.setRole(.body); typed.textColor = BarTheme.ink
        }
        typed.sizeToFit()
        typed.frame.origin = NSPoint(x: BarTheme.wordPadding, y: (fieldHeight - typed.frame.height) / 2)
        well.addSubview(typed)
        let glyphs = menu.typed.isEmpty ? 0 : BarTheme.width(of: menu.typed, in: .body)
        addCaret(to: well, at: BarTheme.wordPadding + glyphs, role: .body)
        top = fieldY - Grid.close

        for (index, row) in rows {
            let y = top - rowHeight
            let line = ListLine(frame: NSRect(x: inset, y: y, width: width - inset * 2, height: rowHeight))
            line.choose(index == menu.selection)
            line.label.stringValue = row.name
            let count = NSTextField(labelWithString: "\(row.count)")
            count.setRole(.meta, tabular: true)
            count.textColor = BarTheme.secondaryColor
            line.setTrailing([count])
            line.setAccessibilityElement(true)
            line.setAccessibilityLabel("\(row.name), \(row.count) clips")
            plate.addSubview(line)
            shownSourceRows.append(row.name)
            top = y
            if index == 0, ruled {
                let rule = NSView(frame: NSRect(x: inset, y: top - Self.ruleRoom / 2, width: width - inset * 2,
                                                height: Ceramic.Edge.line * 2))
                rule.wantsLayer = true
                rule.layer?.backgroundColor = Ceramic.resolved(BarTheme.hairline)
                plate.addSubview(rule)
                top -= Self.ruleRoom
            }
        }
        root.addSubview(plate)
    }

    private static let menuWidth: CGFloat = 272
    private static let ruleRoom = Grid.close * 2
    private static let actionKeyGap = Grid.section
    private static let actionRole = BarTheme.Role.body

    private func actionLabelWidth(_ text: String) -> CGFloat {
        let field = NSTextField(labelWithString: text)
        field.setRole(Self.actionRole)
        field.sizeToFit()
        return ceil(field.frame.width)
    }

    private func separatorIndex(_ actions: [Action]) -> Int? {
        guard let first = actions.firstIndex(where: \.isDestructive), first > 0 else { return nil }
        return first
    }

    private func actionSize(_ actions: [Action]) -> NSSize {
        let widest = actions.map { actionLabelWidth($0.label) }.max() ?? 0
        let widestKey = actions.map { Key.width(of: $0.key) }.max() ?? 0
        let width = BarTheme.lineInset * 2 + Grid.part + BarTheme.symbolSize + Grid.part
            + widest + Self.actionKeyGap + widestKey + Grid.part
        var height = CGFloat(actions.count) * BarTheme.lineHeight + BarTheme.lineInset * 2
        if separatorIndex(actions) != nil {
            height += Self.ruleRoom
        }
        return NSSize(width: min(width, BarTheme.measure), height: height)
    }

    private func actionFrame(for id: String?, size: NSSize, layout: Layout, screen: NSRect) -> NSRect {
        var anchor = layout.bar
        if let id, let slot = shownPins.first(where: { $0.value.id == id })?.key,
           let place = layout.places["\(slot)"]
        {
            anchor = place
        } else if let id, let rank = shownRecents.firstIndex(where: { $0.id == id }),
                  let place = layout.places[Self.labels[rank]]
        {
            anchor = place
        }
        var origin = NSPoint(x: anchor.minX, y: anchor.maxY + Self.gap)
        origin.x = min(origin.x, screen.maxX - Self.margin - size.width)
        origin.y = min(origin.y, screen.maxY - Self.margin - size.height)
        return NSRect(origin: origin, size: size)
    }

    private func addActionCard(_ actions: [Action], frame: NSRect) {
        let plate = surface(size: frame.size, fill: .pane, stands: false)
        plate.frame = frame
        plate.setAccessibilityRole(.menu)
        shownActions = actions.map(\.label)

        let rule = separatorIndex(actions)
        let inset = BarTheme.lineInset
        var top = frame.height - inset
        for (offset, action) in actions.enumerated() {
            if offset == rule {
                let line = NSView(frame: NSRect(
                    x: inset, y: top - Self.ruleRoom / 2,
                    width: frame.width - inset * 2, height: Ceramic.Edge.line * 2,
                ))
                line.wantsLayer = true
                line.layer?.backgroundColor = Ceramic.resolved(BarTheme.hairline)
                plate.addSubview(line)
                top -= Self.ruleRoom
            }
            let bottom = top - BarTheme.lineHeight
            let line = ListLine(frame: NSRect(x: inset, y: bottom, width: frame.width - inset * 2,
                                              height: BarTheme.lineHeight))
            line.setLead(ListLine.symbol(action.symbol))
            line.label.stringValue = action.label
            line.setTrailing([Keycaps.cap(action.key)])
            plate.addSubview(line)
            top = bottom
        }
        root.addSubview(plate)
    }

    private func addSaveField(name: String, offered: String, folder: String, frame: NSRect) {
        let plate = surface(size: frame.size, fill: .pane, stands: false, rung: BarTheme.bandRadius)
        plate.frame = frame
        let well = addFieldWell(to: plate, in: plate.bounds.insetBy(dx: BarTheme.bandInset, dy: BarTheme.bandInset))
        shownBand = (plate, well)
        let width = well.bounds.width, height = well.bounds.height

        let symbol = GlyphView(.save, size: BarTheme.glyphBand)
        symbol.contentTintColor = BarTheme.secondaryColor
        symbol.frame = NSRect(x: BarTheme.wordPadding, y: (height - BarTheme.symbolSize) / 2,
                              width: BarTheme.symbolSize, height: BarTheme.symbolSize)
        well.addSubview(symbol)

        let place = NSTextField(labelWithString: "→ " + folder)
        place.setRole(.meta)
        place.textColor = BarTheme.secondaryColor
        place.lineBreakMode = .byTruncatingMiddle
        place.sizeToFit()
        let placeWidth = min(place.frame.width, width * Self.placeShare)
        place.frame = NSRect(x: width - BarTheme.wordPadding - placeWidth, y: (height - place.frame.height) / 2,
                             width: placeWidth, height: place.frame.height)
        well.addSubview(place)

        let field = NSTextField(labelWithString: name.isEmpty ? offered : name)
        field.setRole(.field)
        field.textColor = name.isEmpty ? BarTheme.secondaryColor : BarTheme.ink
        field.lineBreakMode = .byTruncatingHead
        field.sizeToFit()
        let fieldX = symbol.frame.maxX + BarTheme.wordPadding
        let room = place.frame.minX - fieldX - Grid.section
        field.frame = NSRect(x: fieldX, y: (height - field.frame.height) / 2,
                             width: min(field.frame.width, room), height: field.frame.height)
        well.addSubview(field)

        let shown = name.isEmpty ? offered : name
        let glyphs = BarTheme.width(of: shown, in: .field)
        addCaret(to: well, at: field.frame.minX + min(glyphs, field.frame.width), role: .field)
        root.addSubview(plate)
    }

    enum CardFill {
        case pane, slab, well
    }
}

final class SheetView: NSView {
    private let radius: CGFloat
    private let cast = CALayer()

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        cast.shadowOffset = CGSize(width: 0, height: -Grid.tight)
        cast.shadowRadius = Grid.tight + Grid.hair
        cast.shadowOpacity = 1
        layer?.insertSublayer(cast, at: 0)
        tint()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cast.shadowPath = Corners.path(bounds, radius: radius)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tint()
    }

    private func tint() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cast.shadowColor = Ceramic.resolved(BarTheme.shadowInk, in: self)
        cast.shadowOpacity = dark ? 0.42 : 0.16
        CATransaction.commit()
    }
}
