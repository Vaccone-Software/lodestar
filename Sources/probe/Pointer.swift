import AppKit
import CoreGraphics
import Foundation
import Synchronization

func runPointer(_ args: inout [String]) {
    var seconds = 20.0
    if let i = args.firstIndex(of: "--seconds"), i + 1 < args.count {
        seconds = Double(args[i + 1]) ?? seconds
    }
    final class Tally: Sendable {
        let counts = Mutex<[String: Int]>([:])
    }
    let tally = Tally()
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                      eventsOfInterest: mask, callback: { _, type, event, info in
                                          let tally = Unmanaged<Tally>.fromOpaque(info!).takeUnretainedValue()
                                          let name = switch type {
                                          case .mouseMoved: "move"
                                          case .leftMouseDown: "click"
                                          case .rightMouseDown: "right-click"
                                          case .leftMouseDragged: "drag"
                                          case .scrollWheel: "scroll"
                                          default: "\(type.rawValue)"
                                          }
                                          let subtype = event.getIntegerValueField(.mouseEventSubtype)
                                          let appkit = NSEvent(cgEvent: event).map { "\($0.subtype.rawValue)" } ?? "-"
                                          var key = "\(name) subtype=\(subtype) appkit=\(appkit)"
                                          if type == .scrollWheel {
                                              let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
                                              let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
                                              let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
                                              key += " continuous=\(continuous) phased=\(phase != 0 || momentum != 0)"
                                          }
                                          tally.counts.withLock { $0[key, default: 0] += 1 }
                                          return Unmanaged.passUnretained(event)
                                      }, userInfo: Unmanaged.passUnretained(tally).toOpaque())
    else {
        fail("could not install a listening tap (is this terminal trusted?)")
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    print("probe pointer: listening \(Int(seconds)) s — use one device, then the other")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    for (key, count) in tally.counts.withLock({ $0 }).sorted(by: { $0.key < $1.key }) {
        print(String(format: "%6d  %@", count, key))
    }
}
