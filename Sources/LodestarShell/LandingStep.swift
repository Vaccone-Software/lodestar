import AppKit

package final class LandingStep: SlabRow {
    private var held: Slab.Flip?
    private weak var row: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        flipsLook = false
        reservesTop = true
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package func viewDidMoveToSuperview() {
        held?.active = false
        held = superview.map { Slab.Flip($0, active: true) }
        super.viewDidMoveToSuperview()
        if let row {
            Slab.settleKeys(in: row)
        }
        row = superview
        if let superview {
            Slab.settleKeys(in: superview)
        }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        held?.settle()
    }
}
