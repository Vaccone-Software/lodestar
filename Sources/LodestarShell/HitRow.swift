import AppKit

package final class HitRow: ListRow {
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
