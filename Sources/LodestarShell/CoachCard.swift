import AppKit

package enum CoachCard {
    package struct Offer {
        var sentence: String
        var icons: [NSImage]
        var name: String
        var address: [String]
        var record: String
        var accept: () -> Void
        var decline: () -> Void

        package init(sentence: String, icons: [NSImage], name: String, address: [String], record: String, accept: @escaping () -> Void, decline: @escaping () -> Void) {
            self.sentence = sentence
            self.icons = icons
            self.name = name
            self.address = address
            self.record = record
            self.accept = accept
            self.decline = decline
        }
    }

    static let inset = BarTheme.paneInset
    static let textInset = Grid.part
    static let width = BarTheme.offerWidth
    static let maxWidth = BarTheme.offerMaxWidth

    static func build(_ offer: Offer) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false

        let voice = NSTextField(wrappingLabelWithString: offer.sentence)
        voice.setRole(.quietVoice)
        voice.textColor = BarTheme.ink
        voice.preferredMaxLayoutWidth = maxWidth - textInset * 2
        voice.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(voice)

        let row = OfferRow()
        row.title.stringValue = offer.name
        if !offer.icons.isEmpty {
            row.setLead(RowIcon.overlapped(offer.icons))
        }
        let accept = Keycaps.CapGroup(strokes: Keycaps.strokes(["lode"], double: true, lit: true),
                                      action: offer.accept)
        accept.setAccessibilityLabel("Accept")
        row.titleLine.addArrangedSubview(Keycaps.strokes(offer.address, quiet: true))
        row.setTrailing([accept])
        card.addSubview(row)

        let decline = Keycaps.CapGroup(strokes: Keycaps.strokes(["lode", "⌫"]), action: offer.decline)
        decline.setAccessibilityLabel("Not now")
        let notNow = KeyWords("Not now")
        notNow.setContentCompressionResistancePriority(.required, for: .horizontal)
        let way = NSStackView(views: [decline, notNow])
        way.orientation = .horizontal
        way.alignment = .centerY
        way.spacing = Grid.close
        way.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(way)
        let record = KeyWords(offer.record)
        record.column = { [unowned way] in maxWidth - textInset * 2 - way.fittingSize.width - Grid.close }
        record.setContentCompressionResistancePriority(.required, for: .horizontal)
        card.addSubview(record)
        let ease = record.trailingAnchor.constraint(lessThanOrEqualTo: way.leadingAnchor, constant: -Grid.close * 2)
        ease.priority = NSLayoutConstraint.Priority(700)

        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: width),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
            voice.topAnchor.constraint(equalTo: card.topAnchor, constant: Grid.part),
            voice.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: textInset),
            voice.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -textInset),
            row.topAnchor.constraint(equalTo: voice.bottomAnchor, constant: Grid.close),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            record.topAnchor.constraint(equalTo: row.bottomAnchor, constant: Grid.close),
            record.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: textInset),
            record.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Grid.tight),
            record.trailingAnchor.constraint(lessThanOrEqualTo: way.leadingAnchor, constant: -Grid.close),
            ease,
            way.topAnchor.constraint(equalTo: record.topAnchor),
            way.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -textInset),
        ])
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel("\(offer.sentence). \(offer.record.replacingOccurrences(of: noBreak, with: " "))")
        return card
    }

    package final class OfferRow: ListRow {
        init() {
            super.init(height: BarTheme.rowHeight, titleRole: .label)
            choose(true)
        }

        required init?(coder _: NSCoder) {
            nil
        }
    }

    package static func displayName(_ name: String) -> String {
        guard name == name.lowercased() else { return name }
        return name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    package static func record(from evidence: String) -> String {
        let first = evidence.components(separatedBy: " · ").first ?? evidence
        return unbroken(first.trimmingCharacters(in: .whitespaces))
    }

    static let noBreak = "\u{00A0}"

    static func unbroken(_ text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        func figure(_ word: String) -> Bool {
            word.contains(where: \.isNumber)
        }
        var out = ""
        for (index, word) in words.enumerated() {
            if index > 0 {
                let before = words[index - 1]
                let joined = !before.hasSuffix(",")
                    && (figure(word) || (figure(before) && !before.hasSuffix("×")))
                out += joined ? noBreak : " "
            }
            out += word
        }
        return out
    }
}
