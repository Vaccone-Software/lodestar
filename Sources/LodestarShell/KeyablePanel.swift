import AppKit

/// Titled with a hidden title bar: a borderless key window gets a square shadow and hairline around rounded glass.
package final class KeyablePanel: CeramicPanel {
    override package var canBecomeKey: Bool {
        true
    }

    override package var canBecomeMain: Bool {
        false
    }

    package var onKeyEquivalent: ((NSEvent) -> Bool)?
    package var onKeyDown: ((NSEvent) -> Bool)?

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onKeyEquivalent, onKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override package func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let onKeyDown, onKeyDown(event) {
            return
        }
        super.sendEvent(event)
    }

    override package init(contentRect: NSRect, styleMask _: NSWindow.StyleMask,
                          backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool)
    {
        super.init(contentRect: contentRect,
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                   backing: backingStoreType, defer: flag)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isMovable = false
    }
}
