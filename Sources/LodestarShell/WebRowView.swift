import AppKit
import LodestarConfig
import LodestarCore

package struct WebRow {
    package enum Kind {
        case link, domain, search

        package var menuKind: WebMenu.RowKind {
            switch self {
            case .link: .link
            case .domain: .domain
            case .search: .search
            }
        }
    }

    package let kind: Kind
    let title: String
    package let url: String
    package let raw: String
    package var name: String?
    package var pinnedProfileKey: String?
    package let resolution: ProfileResolution
    package var profile: BrowserProfile {
        resolution.profile
    }

    package let target: WebDestination

    package init(kind: Kind, title: String, url: String, raw: String, name: String? = nil, pinnedProfileKey: String? = nil, resolution: ProfileResolution, target: WebDestination) {
        self.kind = kind
        self.title = title
        self.url = url
        self.raw = raw
        self.name = name
        self.pinnedProfileKey = pinnedProfileKey
        self.resolution = resolution
        self.target = target
    }
}

package final class WebRowView: ListRow {
    private let chipLabel = NSTextField(labelWithString: "")
    private let chip = FlatChip()
    private var kind: WebRow.Kind?
    private var selectedState = false
    private let enter = Key("⏎")

    package init(height: CGFloat) {
        super.init(height: height)
        enter.lit = true
        enter.isHidden = true

        chipLabel.setRole(.key)
        chipLabel.translatesAutoresizingMaskIntoConstraints = false
        chip.wantsLayer = true
        chip.layer?.cornerRadius = BarTheme.controlRadius
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(chipLabel)
        NSLayoutConstraint.activate([
            chipLabel.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: Grid.half),
            chipLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -Grid.half),
            chipLabel.topAnchor.constraint(equalTo: chip.topAnchor, constant: Grid.hair),
            chipLabel.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -Grid.hair),
        ])
        setTrailing([chip, enter])
        restyle()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func configure(_ row: WebRow, showsProfile: Bool) {
        kind = row.kind
        if title.stringValue != row.title {
            // An attributed title brings its own paragraph style, so tail truncation must be set again here.
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            var attributes = BarTheme.attributes(.title, color: BarTheme.ink)
            attributes[.paragraphStyle] = paragraph
            let text = NSMutableAttributedString(string: row.title, attributes: attributes)
            if row.kind == .link, let name = row.name, row.title.hasPrefix(name) {
                let rest = NSRange(location: (name as NSString).length,
                                   length: (row.title as NSString).length - (name as NSString).length)
                text.addAttribute(.foregroundColor, value: BarTheme.secondaryColor, range: rest)
            }
            title.attributedStringValue = text
            title.followLook()
        }
        if chipLabel.stringValue != row.target.label {
            chipLabel.stringValue = row.target.label
        }
        chip.isHidden = !showsProfile
        refreshTrailing()
    }

    package var showsProfile: Bool {
        !chip.isHidden
    }

    package func setSelected(_ selected: Bool) {
        guard selected != selectedState else { return }
        selectedState = selected
        restyle()
    }

    private func restyle() {
        choose(selectedState)
        chipLabel.textColor = BarTheme.secondaryColor
        enter.isHidden = !selectedState
        refreshTrailing()
    }
}
