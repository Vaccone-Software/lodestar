import AppKit

package final class TileHit: HandButton {
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        (superview as? TileColumn)?.press(flag)
    }
}
