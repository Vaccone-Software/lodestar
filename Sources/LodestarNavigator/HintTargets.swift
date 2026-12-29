import AppKit
import LodestarCore
import LodestarShell
import LodestarWindows

enum HintTargets {
    struct Target {
        let element: AXUIElement
        let frame: CGRect
        let isTextInput: Bool
        let viaAction: Bool
    }

    private static let pressableRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXComboBox", "AXDisclosureTriangle", "AXMenuItem",
        "AXSegment", "AXSwitch", "AXToggle",
    ]
    private static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField",
    ]

    private static let actionShareCap = 0.05

    static func owner(of point: CGPoint, among targets: [Target]) -> Target? {
        targets
            .filter { $0.frame.contains(point) }
            .min { a, b in
                let areaA = a.frame.width * a.frame.height
                let areaB = b.frame.width * b.frame.height
                if areaA != areaB {
                    return areaA < areaB
                }
                return !a.viaAction && b.viaAction
            }
    }

    static func point(on frame: CGRect, within window: CGRect, displays: [CGRect]) -> CGPoint {
        let inWindow = frame.intersection(window)
        let shown = inWindow.isEmpty ? frame : inWindow
        let seen = displays.map(shown.intersection).filter { !$0.isEmpty }
            .max { $0.width * $0.height < $1.width * $1.height } ?? shown
        return CGPoint(x: seen.midX, y: seen.midY)
    }

    static func fire(_ target: Target, within window: CGRect, press: ClickPress) {
        let point = point(on: target.frame, within: window, displays: Displays.allBounds())
        Pointer.post(press.steps(at: point))
        Log.info("hint", ["action": press.rawValue, "text": target.isTextInput])
    }

    static func harvest(window: WindowModel.Window, capacity: Int,
                        completion: @escaping ([Target]) -> Void)
    {
        let windowElement = window.element
        let windowFrame = window.frame
        let pid = window.pid
        let began = ContinuousClock.now

        DispatchQueue.global(qos: .userInitiated).async {
            let app = AXUIElementCreateApplication(pid)
            AXWarmer.ask(app, pid: pid)

            var found: [Target] = []
            var seenFrames = Set<String>()
            var visited = 0
            var byAction = 0
            var announced = false
            let windowArea = max(windowFrame.width * windowFrame.height, 1)
            let deadline = ContinuousClock.now + .seconds(1.2)
            let batch = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                         kAXChildrenAttribute] as CFArray

            func add(_ element: AXUIElement, frame: CGRect, isTextInput: Bool,
                     viaAction: Bool) -> Bool
            {
                if found.count >= capacity, viaAction || isTextInput {
                    return false
                }
                guard frame.isOnAScreensScale else { return false }
                let key = "\(Int(frame.minX)):\(Int(frame.minY)):\(Int(frame.width))"
                guard !seenFrames.contains(key) else { return false }
                seenFrames.insert(key)
                found.append(Target(element: element, frame: frame,
                                    isTextInput: isTextInput, viaAction: viaAction))
                if viaAction {
                    byAction += 1
                }
                if !announced, found.count >= capacity {
                    announced = true
                    let chipsFull = found
                    DispatchQueue.main.async { completion(chipsFull) }
                }
                return true
            }

            @discardableResult
            func walk(_ element: AXUIElement, depth: Int) -> Bool {
                guard depth < 28, visited < 9000, ContinuousClock.now < deadline else { return false }
                visited += 1

                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(
                          element, batch, AXCopyMultipleAttributeOptions(rawValue: 0),
                          &values,
                      ) == .success,
                      let array = values as? [CFTypeRef], array.count == 4 else { return false }

                var frame: CGRect?
                if CFGetTypeID(array[1]) == AXValueGetTypeID(),
                   CFGetTypeID(array[2]) == AXValueGetTypeID()
                {
                    var point = CGPoint.zero
                    var size = CGSize.zero
                    if AXValueGetValue(array[1] as! AXValue, .cgPoint, &point),
                       AXValueGetValue(array[2] as! AXValue, .cgSize, &size)
                    {
                        frame = CGRect(origin: point, size: size)
                    }
                }
                if let frame, frame.width > 1, frame.height > 1,
                   !frame.intersects(windowFrame.insetBy(dx: -Grid.close, dy: -Grid.close))
                {
                    return false
                }

                var yielded = false
                var pending: (element: AXUIElement, frame: CGRect)?
                if let role = array[0] as? String, let frame,
                   frame.width >= 5, frame.height >= 5, frame.intersects(windowFrame)
                {
                    let pressable = Self.pressableRoles.contains(role)
                    let textInput = Self.textRoles.contains(role)
                    if pressable || textInput {
                        yielded = add(element, frame: frame,
                                      isTextInput: textInput && !pressable, viaAction: false)
                    } else if found.count < capacity, frame.width * frame.height <= windowArea * Self.actionShareCap {
                        var actions: CFArray?
                        AXUIElementCopyActionNames(element, &actions)
                        if (actions as? [String] ?? []).contains(kAXPressAction as String) {
                            pending = (element, frame)
                        }
                    }
                }

                let mark = found.count
                if CFGetTypeID(array[3]) == CFArrayGetTypeID(),
                   let children = array[3] as? [AXUIElement]
                {
                    for child in children {
                        walk(child, depth: depth + 1)
                    }
                }
                if let pending, found.count == mark, found.count < capacity {
                    yielded = add(pending.element, frame: pending.frame,
                                  isTextInput: false, viaAction: true) || yielded
                }
                return yielded || found.count > mark
            }

            walk(windowElement, depth: 0)
            let elapsed = Int(began.secondsElapsed * 1000)

            DispatchQueue.main.async {
                Log.info("hints", ["targets": found.count, "byAction": byAction,
                                   "visited": visited, "ms": elapsed, "batched": true,
                                   "owners": found.count > capacity])
                if !announced || found.count > capacity {
                    completion(found)
                }
            }
        }
    }
}

enum ClickPress: String {
    case plain = "click"
    case right = "right-click"
    case command = "command-click"

    init(control: Bool, command: Bool) {
        self = control ? .right : command ? .command : .plain
    }

    func steps(at point: CGPoint) -> [SyntheticPointer.Step] {
        SyntheticPointer.click(at: point, right: self == .right, command: self == .command)
    }
}

enum Pointer {
    private static let queue = DispatchQueue(label: "lodestar.pointer.post", qos: .userInteractive)
    static var post: ([SyntheticPointer.Step]) -> Void = postToSystem

    static let postToSystem: ([SyntheticPointer.Step]) -> Void = { steps in
        guard !steps.isEmpty else { return }
        queue.async {
            for (index, step) in steps.enumerated() {
                let right = step.type == .rightMouseDown || step.type == .rightMouseUp
                    || step.type == .rightMouseDragged
                guard let event = CGEvent(mouseEventSource: nil, mouseType: step.type,
                                          mouseCursorPosition: step.point,
                                          mouseButton: right ? .right : .left) else { continue }
                event.setIntegerValueField(.eventSourceUserData, value: SystemEvents.ownMark)
                event.flags = event.flags.withoutModifiers.union(step.flags)
                if step.type == .leftMouseDown || step.type == .leftMouseUp
                    || step.type == .rightMouseDown || step.type == .rightMouseUp
                {
                    event.setIntegerValueField(.mouseEventClickState, value: 1)
                }
                SystemEvents.post(event, tap: .cghidEventTap)
                if step.type == .mouseMoved {
                    SystemEvents.warp(step.point)
                    if index + 1 < steps.count {
                        usleep(40000)
                    }
                } else if step.type == .leftMouseDown || step.type == .rightMouseDown {
                    usleep(30000)
                }
            }
        }
    }

    static func location() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let primaryHeight = Screens.primaryHeight
        return CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
    }
}
