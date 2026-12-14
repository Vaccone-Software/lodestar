import AppKit
import LodestarCore

enum Row {
    static let detailSeparator = " · "
    static let pathSeparator = " › "

    static func detail(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: detailSeparator)
    }

    static func path(_ names: [String]) -> String {
        names.filter { !$0.isEmpty }.joined(separator: pathSeparator)
    }
}

package final class RowDot: NSView {
    package enum Tone: Equatable {
        case ink, quiet
    }

    let tone: Tone

    package init(_ tone: Tone) {
        self.tone = tone
        super.init(frame: NSRect(x: 0, y: 0, width: BarTheme.dotDiameter, height: BarTheme.dotDiameter))
        wantsLayer = true
        layer?.cornerRadius = BarTheme.dotRadius
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: BarTheme.dotDiameter, height: BarTheme.dotDiameter)
    }

    var fill: NSColor {
        tone == .ink ? BarTheme.ink : BarTheme.secondaryColor
    }

    override package var wantsUpdateLayer: Bool {
        true
    }

    override package func updateLayer() {
        layer?.backgroundColor = Ceramic.resolved(fill, in: self)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class DotColumn: NSView {
    private let dot: RowDot

    init(marked: Bool, tone: RowDot.Tone = .ink) {
        dot = RowDot(tone)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = !marked
        addSubview(dot)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: BarTheme.dotColumnWidth),
            heightAnchor.constraint(equalToConstant: BarTheme.dotDiameter),
            dot.centerXAnchor.constraint(equalTo: centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(false)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    var marked: Bool {
        get { !dot.isHidden }
        set { dot.isHidden = !newValue }
    }

    var mark: RowDot {
        dot
    }
}

package final class KeyWords: NSView {
    package let label: NSTextField
    let role: BarTheme.Role
    private let size = KeySize.standard
    private let truncates: Bool

    package init(_ text: String, role: BarTheme.Role = .meta, color: NSColor = BarTheme.secondaryColor,
                 truncates: Bool = true)
    {
        self.truncates = truncates
        self.role = role
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.setRole(role)
        label.textColor = color
        label.lineBreakMode = truncates ? .byTruncatingTail : .byClipping
        label.translatesAutoresizingMaskIntoConstraints = true
        addSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    var stringValue: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    var textColor: NSColor? {
        get { label.textColor }
        set { label.textColor = newValue }
    }

    override package var intrinsicContentSize: NSSize {
        guard let limit = wrapWidth else {
            return NSSize(width: label.intrinsicContentSize.width, height: size.height)
        }
        let natural = naturalWidth
        guard natural > limit else {
            setWrapping(false)
            return NSSize(width: natural, height: size.height)
        }
        setWrapping(true, within: limit)
        let height = label.intrinsicContentSize.height
        return NSSize(width: limit, height: max(size.faceHeight, firstLineFromTop + height - label.firstBaselineOffsetFromTop) + size.side)
    }

    var column: (() -> CGFloat)? {
        didSet {
            if column == nil {
                setWrapping(false)
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private var wrapWidth: CGFloat? {
        column?()
    }

    var naturalWidth: CGFloat {
        let wasWrapping = label.cell?.wraps ?? false
        setWrapping(false)
        let width = label.intrinsicContentSize.width
        if wasWrapping, let limit = wrapWidth, width > limit {
            setWrapping(true, within: limit)
        }
        return width
    }

    private func setWrapping(_ on: Bool, within width: CGFloat = 0) {
        if on {
            label.cell?.wraps = true
            label.cell?.isScrollable = false
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            label.cell?.truncatesLastVisibleLine = false
            label.preferredMaxLayoutWidth = width
        } else {
            label.cell?.wraps = false
            label.lineBreakMode = truncates ? .byTruncatingTail : .byClipping
            label.maximumNumberOfLines = 1
            label.preferredMaxLayoutWidth = 0
        }
    }

    private var firstLineFromTop: CGFloat {
        size.faceHeight - (baseline - size.side)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        place()
    }

    var baseline: CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        let night = BarTheme.isNight(effectiveAppearance)
        let face = CGRect(x: 0, y: size.side, width: 0, height: size.faceHeight)
        if role == .meta {
            return KeyLegend.place(KeyLegend.shared, size: size, night: night, in: face, scale: scale).origin.y
        }
        let capital = (label.font ?? role.font).capHeight
        return ((face.midY - capital / 2) * scale).rounded() / scale
    }

    private func place() {
        if label.cell?.wraps == true, label.lineBreakMode == .byWordWrapping {
            return placeWrapped()
        }
        let frame = label.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: bounds.width, height: label.intrinsicContentSize.height))
        let scale = window?.backingScaleFactor ?? 2
        let y = ((baseline - label.baselineOffsetFromBottom) * scale).rounded() / scale
        label.frame = NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
    }

    private func placeWrapped() {
        let scale = window?.backingScaleFactor ?? 2
        let height = label.intrinsicContentSize.height
        let frame = label.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: bounds.width, height: height))
        let top = bounds.height - firstLineFromTop + label.firstBaselineOffsetFromTop
        let y = ((top - frame.height) * scale).rounded() / scale
        label.frame = NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
    }

    var drawnBaseline: CGFloat {
        label.frame.minY + label.baselineOffsetFromBottom
    }
}

package final class LegendRow: NSView {
    let line: NSStackView

    package init(_ line: NSStackView) {
        self.line = line
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        let tight = trailingAnchor.constraint(equalTo: line.trailingAnchor)
        tight.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: BarTheme.legendHeight),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            tight,
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    override package func accessibilityLabel() -> String? {
        line.accessibilityLabel()
    }
}

package class ListRow: SlabRow {
    package let titleLine = NSStackView()
    package let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let trailing = NSStackView()
    private let block = NSStackView()
    private var leading: NSLayoutConstraint!
    private var leadLeading: NSLayoutConstraint?
    private var toTrailing: NSLayoutConstraint!
    private var toEdge: NSLayoutConstraint!
    private(set) var lead: NSView?
    let trailingCentredOnRow: Bool

    package init(height: CGFloat, titleRole: BarTheme.Role = .title, trailingCentredOnRow: Bool = false) {
        self.trailingCentredOnRow = trailingCentredOnRow
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupSlab()
        heightAnchor.constraint(equalToConstant: height).isActive = true

        title.setRole(titleRole)
        title.textColor = BarTheme.ink
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setRole(.meta)
        detail.textColor = BarTheme.secondaryColor
        detail.lineBreakMode = .byTruncatingTail
        detail.translatesAutoresizingMaskIntoConstraints = false
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.isHidden = true

        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = Grid.close
        titleLine.addArrangedSubview(title)
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = BarTheme.detailGap
        block.translatesAutoresizingMaskIntoConstraints = false
        block.addArrangedSubview(titleLine)
        block.addArrangedSubview(detail)
        addSubview(block)

        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = Grid.close
        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(trailing)

        leading = block.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.part)
        toTrailing = block.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Grid.part)
        toEdge = block.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Grid.part)
        NSLayoutConstraint.activate([
            leading,
            block.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Grid.part),
            trailing.centerYAnchor.constraint(equalTo: trailingCentredOnRow ? centerYAnchor : title.centerYAnchor),
        ])
        refreshTrailing()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func setLead(_ view: NSView?) {
        lead?.removeFromSuperview()
        leadLeading = nil
        lead = view
        leading.isActive = false
        if let view {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            leadLeading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.part)
            leading = block.leadingAnchor.constraint(equalTo: view.trailingAnchor, constant: Grid.part)
            NSLayoutConstraint.activate([leadLeading!, view.centerYAnchor.constraint(equalTo: title.centerYAnchor)])
        } else {
            leading = block.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.part)
        }
        leading.isActive = true
    }

    package func setTrailing(_ views: [NSView]) {
        for view in trailing.arrangedSubviews {
            trailing.removeArrangedSubview(view); view.removeFromSuperview()
        }
        for view in views {
            trailing.addArrangedSubview(view)
        }
        refreshTrailing()
    }

    package func refreshTrailing() {
        let shown = trailing.arrangedSubviews.contains { !$0.isHidden }
        toTrailing.isActive = shown
        toEdge.isActive = !shown
    }

    var detailText: String {
        get { detail.stringValue }
        set {
            if detail.stringValue != newValue {
                detail.stringValue = newValue
            }
            detail.isHidden = newValue.isEmpty
        }
    }
}

package enum RowIcon {
    package static func view(_ image: NSImage?, size: CGFloat = BarTheme.appIconSize) -> NSImageView {
        let view = NSImageView(image: image ?? NSImage())
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: size),
            view.heightAnchor.constraint(equalToConstant: size),
        ])
        return view
    }

    static func overlapped(_ images: [NSImage]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = -BarTheme.titleIconOverlap
        for image in images.prefix(2) {
            stack.addArrangedSubview(view(image, size: BarTheme.titleIconSize))
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }
}

package class ListLine: SlabRow {
    package let label = NSTextField(labelWithString: "")
    let trailing = NSStackView()
    let padding: CGFloat
    private var lead: NSView?
    private var leading: NSLayoutConstraint!
    private var toTrailing: NSLayoutConstraint!
    private var toEdge: NSLayoutConstraint!

    package init(frame: NSRect = .zero, padding: CGFloat = Grid.part) {
        self.padding = padding
        super.init(frame: frame)
        setupSlab()
        radius = BarTheme.lineRadius
        label.setRole(.body)
        label.textColor = BarTheme.ink
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = Grid.close
        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(trailing)
        leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding)
        toTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Grid.part)
        toEdge = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -padding)
        NSLayoutConstraint.activate([
            leading,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshTrailing()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func setLead(_ view: NSView?) {
        lead?.removeFromSuperview()
        lead = view
        leading.isActive = false
        if let view {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            leading = label.leadingAnchor.constraint(equalTo: view.trailingAnchor, constant: Grid.part)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
                view.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        } else {
            leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding)
        }
        leading.isActive = true
    }

    package func setTrailing(_ views: [NSView]) {
        for view in trailing.arrangedSubviews {
            trailing.removeArrangedSubview(view); view.removeFromSuperview()
        }
        for view in views {
            trailing.addArrangedSubview(view)
        }
        refreshTrailing()
    }

    package func refreshTrailing() {
        let shown = trailing.arrangedSubviews.contains { !$0.isHidden }
        toTrailing.isActive = shown
        toEdge.isActive = !shown
    }

    package static func symbol(_ glyph: Glyph, tint: NSColor = BarTheme.ink) -> NSImageView {
        let view = GlyphView(glyph)
        view.contentTintColor = tint
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
            view.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
        ])
        return view
    }
}
