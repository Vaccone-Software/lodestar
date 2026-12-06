import AppKit

extension BarTheme {
    static let phi: CGFloat = 1.618_033_988_75
    static let pillHeight: CGFloat = 44
    static let surfaceRadius: CGFloat = pillHeight / 2
    static let controlRadius: CGFloat = surfaceRadius / (phi * phi)
    static let markRadius: CGFloat = controlRadius / (phi * phi)

    static func hairlineRadius(width: CGFloat) -> CGFloat {
        width / 2
    }

    static func nested(outer: CGFloat, inset: CGFloat, rung: CGFloat = markRadius) -> CGFloat {
        max(rung, outer - inset)
    }

    static let paneRowRadius: CGFloat = nested(outer: surfaceRadius, inset: Grid.part, rung: controlRadius)

    static let bandInset: CGFloat = Grid.tight
    static let bandRadius: CGFloat = controlRadius + bandInset

    static func radius(_ rung: CGFloat, height: CGFloat) -> CGFloat {
        min(rung, height / 2)
    }

    enum Grid {
        static let hair: CGFloat = 2
        static let tight: CGFloat = 4
        static let close: CGFloat = 8
        static let part: CGFloat = 12
        static let group: CGFloat = 16
        static let section: CGFloat = 24
        static let margin: CGFloat = 32
        static let column: CGFloat = 48
        static let half: CGFloat = 6

        static let steps: [CGFloat] = [hair, tight, close, part, group, section, margin, column]
    }

    static let wordPadding: CGFloat = Grid.part
    static let chevronGap: CGFloat = Grid.close

    static let paneInset: CGFloat = Grid.part
    static let fieldInset: CGFloat = paneInset + Grid.part
    static let topLine: CGFloat = 0.64

    static var fieldArea: CGFloat {
        paneInset + inputHeight
    }

    static func rowsArea(count: Int, rowHeight: CGFloat = BarTheme.rowHeight) -> CGFloat {
        guard count > 0 else { return paneInset }
        return Grid.close + CGFloat(count) * rowHeight + CGFloat(count - 1) * Grid.hair + paneInset
    }

    enum Field {
        static let number: CGFloat = 72
        static let narrow: CGFloat = 80
        static let short: CGFloat = 112
        static let profile: CGFloat = 168
        static let keyName: CGFloat = 128
        static let regular: CGFloat = 176
        static let menu: CGFloat = 208
        static let wide: CGFloat = 280
    }

    static let panelWidth: CGFloat = 640
    static let inputHeight: CGFloat = 60
    static let rowHeight: CGFloat = 48
    static let detailRowHeight: CGFloat = rowHeight + Grid.tight
    static let settingMinimumHeight: CGFloat = rowHeight
    static let lineHeight: CGFloat = 32
    static let lineInset: CGFloat = Grid.close
    static let lineRadius: CGFloat = nested(outer: surfaceRadius, inset: lineInset, rung: controlRadius)
    static let legendHeight: CGFloat = keyHeight
    static let legendGap: CGFloat = Grid.close
    static let rowGap: CGFloat = Grid.hair
    static let dotColumnWidth: CGFloat = Grid.group
    static let detailGap: CGFloat = Grid.hair
    static let keyHeight: CGFloat = KeySize.standard.height
    static let appIconSize: CGFloat = 32
    static let symbolSize: CGFloat = 16
    static let minTarget: CGFloat = 24
    static let fieldHeight: CGFloat = 32
    static let bandHeight: CGFloat = fieldHeight + bandInset * 2
    static let unplaced = NSRect(x: 0, y: 0, width: 100, height: 100)
    static let titleIconSize: CGFloat = 24
    static let titleIconOverlap: CGFloat = Grid.half
    static let offerWidth: CGFloat = 428
    static let offerMaxWidth: CGFloat = 540
    static let caretWidth: CGFloat = 1.5
    static let caretHeight: CGFloat = 20
    static let bodyCaretHeight: CGFloat = 18
    static func caretHeight(forPointSize size: CGFloat) -> CGFloat {
        size >= Scale.input ? caretHeight : bodyCaretHeight
    }

    static let draftBarWidth: CGFloat = 3
    static let switchWidth: CGFloat = 32
    static let switchTrackHeight: CGFloat = 16
    static let measure: CGFloat = 380
}

typealias Grid = BarTheme.Grid
