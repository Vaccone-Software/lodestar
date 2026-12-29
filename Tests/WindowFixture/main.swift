import AppKit

final class FixtureWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        visible ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }

    override var canBecomeKey: Bool {
        false
    }

    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        guard attribute == .size, let size = (value as? NSValue)?.sizeValue else {
            return super.accessibilitySetValue(value, forAttribute: attribute)
        }
        let top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - size.height, width: size.width, height: size.height),
                 display: false)
    }
}

func rect(_ text: Substring) -> CGRect? {
    let parts = text.split(separator: ",").compactMap { Double($0) }
    guard parts.count == 4 else { return nil }
    return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
}

var frames: [CGRect] = []
var titles: [String] = []
var visible = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--frames": frames = (arguments.next() ?? "").split(separator: ";").compactMap(rect)
    case "--titles": titles = (arguments.next() ?? "").split(separator: ",").map(String.init)
    case "--visible": visible = true
    default: break
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let mainHeight = NSScreen.screens.first?.frame.height ?? 0
var windows: [FixtureWindow] = []
for (index, frame) in frames.enumerated() {
    let cocoa = NSRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    let window = FixtureWindow(contentRect: cocoa,
                               styleMask: [.titled, .resizable, .miniaturizable, .closable],
                               backing: .buffered, defer: false)
    window.title = index < titles.count ? titles[index] : "Fixture \(index + 1)"
    window.isReleasedWhenClosed = false
    if !visible {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
    }
    window.setFrame(cocoa, display: false)
    window.orderFrontRegardless()
    windows.append(window)
}

print("ready " + windows.map { String($0.windowNumber) }.joined(separator: " "))
fflush(stdout)

Thread.detachNewThread {
    while readLine() != nil {}
    DispatchQueue.main.async { exit(0) }
}

app.run()
