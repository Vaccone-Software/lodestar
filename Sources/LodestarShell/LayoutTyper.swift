import Carbon.HIToolbox
import Foundation

package final class LayoutTyper {
    private let source: () -> Data?
    private var dead: UInt32 = 0

    package init(source: @escaping () -> Data? = LayoutTyper.currentLayout) {
        self.source = source
    }

    var pending: Bool {
        dead != 0
    }

    package func reset() {
        dead = 0
    }

    package func types(keycode: Int64, shift: Bool, option: Bool) -> Bool {
        guard let (text, next) = translate(keycode: keycode, shift: shift, option: option) else { return false }
        return text.isEmpty ? next != 0 : !Self.isControl(text)
    }

    package func type(keycode: Int64, shift: Bool, option: Bool, named: Bool = true) -> String? {
        guard let (text, next) = translate(keycode: keycode, shift: shift, option: option) else { return nil }
        let startsDead = next != 0 && text.isEmpty
        guard option || !named || dead != 0 || startsDead else { return nil }
        dead = next
        return Self.isControl(text) ? "" : text
    }

    private static func isControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private func translate(keycode: Int64, shift: Bool, option: Bool) -> (text: String, dead: UInt32)? {
        guard let data = source() else { return nil }
        var next = dead
        let text = data.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var modifiers = 0
            if shift {
                modifiers |= shiftKey
            }
            if option {
                modifiers |= optionKey
            }
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(layout, UInt16(keycode), UInt16(kUCKeyActionDown),
                                        UInt32(modifiers >> 8), UInt32(LMGetKbdType()), 0,
                                        &next, chars.count, &length, &chars)
            guard status == noErr else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
        return text.map { ($0, $0.isEmpty ? next : 0) }
    }

    static func currentLayout() -> Data? {
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()]
        for case let source? in sources {
            if let data = layout(of: source.takeRetainedValue()) {
                return data
            }
        }
        return nil
    }

    static func layout(id: String) -> Data? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else { return nil }
        return layout(of: source)
    }

    private static func layout(of source: TISInputSource) -> Data? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    }
}
