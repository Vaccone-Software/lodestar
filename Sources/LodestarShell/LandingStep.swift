import AppKit

package final class LandingStep: SlabRow {
    private var held: Slab.Flip?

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
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        held?.settle()
    }
}
