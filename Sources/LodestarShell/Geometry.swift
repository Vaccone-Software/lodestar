import AppKit
import LodestarCore
import LodestarWindows

package extension BarTheme {
    internal static let phi: CGFloat = 1.618_033_988_75
    internal static let pillHeight: CGFloat = 44
    static let surfaceRadius: CGFloat = pillHeight / 2
    static let controlRadius: CGFloat = surfaceRadius / (phi * phi)
    static let markRadius: CGFloat = controlRadius / (phi * phi)
    static let capRadius: CGFloat = surfaceRadius / phi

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
        package static let hair: CGFloat = 2
        package static let tight: CGFloat = 4
        package static let close: CGFloat = 8
        package static let part: CGFloat = 12
        package static let group: CGFloat = 16
        package static let section: CGFloat = 24
        package static let margin: CGFloat = 32
        package static let column: CGFloat = 48
        package static let half: CGFloat = 6

        static let steps: [CGFloat] = [hair, tight, close, part, group, section, margin, column]
    }

    static let wordPadding: CGFloat = Grid.part
    static let chevronGap: CGFloat = Grid.close

    static let paneInset: CGFloat = Grid.part
    static let fieldInset: CGFloat = paneInset + Grid.part
    static let topLine: CGFloat = 0.71
    static let floorRoom: CGFloat = Grid.column

    static func barFrame(width: CGFloat, height: CGFloat,
                         on screen: Screens.Screen = ActivePolicy.presentationScreen) -> NSRect
    {
        let visible = screen.visibleFrame
        let x = min(max(screen.frame.midX - width / 2, visible.minX), visible.maxX - width)
        let line = visible.minY + visible.height * topLine
        let top = min(max(line, visible.minY + floorRoom + height), visible.maxY).rounded()
        return NSRect(x: x.rounded(), y: top - height, width: width, height: height)
    }

    static var fieldArea: CGFloat {
        paneInset + inputHeight
    }

    static func rowsArea(count: Int, rowHeight: CGFloat = BarTheme.rowHeight) -> CGFloat {
        guard count > 0 else { return paneInset }
        return Grid.close + CGFloat(count) * rowHeight + CGFloat(count - 1) * Grid.hair + paneInset
    }

    enum Field {
        package static let number: CGFloat = 72
        package static let narrow: CGFloat = 80
        package static let short: CGFloat = 112
        package static let profile: CGFloat = 168
        package static let keyName: CGFloat = 128
        package static let regular: CGFloat = 176
        package static let menu: CGFloat = 208
        package static let wide: CGFloat = 280
    }

    static let panelWidth: CGFloat = 640
    static let inputHeight: CGFloat = 60
    static let rowHeight: CGFloat = 48
    static let detailRowHeight: CGFloat = rowHeight + Grid.tight
    static let settingMinimumHeight: CGFloat = rowHeight
    static let lineHeight: CGFloat = 32
    static let lineInset: CGFloat = Grid.close
    static let lineRadius: CGFloat = nested(outer: surfaceRadius, inset: lineInset, rung: controlRadius)
    internal static let legendHeight: CGFloat = keyHeight
    internal static let legendGap: CGFloat = Grid.close
    static let rowGap: CGFloat = Grid.hair
    internal static let dotColumnWidth: CGFloat = Grid.group
    internal static let detailGap: CGFloat = Grid.hair
    static let keyHeight: CGFloat = KeySize.standard.height
    static let appIconSize: CGFloat = 32
    static let symbolSize: CGFloat = 16
    static let minTarget: CGFloat = 24
    static let fieldHeight: CGFloat = 32
    static let bandHeight: CGFloat = fieldHeight + bandInset * 2
    static let unplaced = NSRect(x: 0, y: 0, width: 100, height: 100)
    internal static let titleIconSize: CGFloat = 24
    internal static let titleIconOverlap: CGFloat = Grid.half
    internal static let offerWidth: CGFloat = 428
    internal static let offerMaxWidth: CGFloat = 540
    internal static let caretWidth: CGFloat = 1.5
    static let caretHeight: CGFloat = 20
    internal static let bodyCaretHeight: CGFloat = 18
    static func caretHeight(forPointSize size: CGFloat) -> CGFloat {
        size >= Scale.input ? caretHeight : bodyCaretHeight
    }

    static let draftBarWidth: CGFloat = 3
    internal static let switchWidth: CGFloat = 32
    internal static let switchTrackHeight: CGFloat = 16
    static let measure: CGFloat = 380
}

package typealias Grid = BarTheme.Grid
