import Carbon.HIToolbox
import Foundation
import LodestarCore
import LodestarEngine

package enum KeyboardLayout {
    private static let homeRowCodes: [Int64] = [38, 40, 37, 3, 2, 1, 0, 4, 5]
    private static let topRowCodes: [Int64] = [32, 34, 31, 35, 15, 14, 13, 12, 16, 17]
    private static let bottomRowCodes: [Int64] = [46, 45, 9, 8, 7, 6, 11]

    package static func install() {
        Keys.apply(layout: Keys.layoutOverlay(translated: characterTranslations()))
    }

    static func chipAlphabet() -> String {
        let rows = [row(homeRowCodes) ?? HintLabels.homeRow, row(topRowCodes), row(bottomRowCodes)]
        var seen = Set<Character>()
        var letters = ""
        for character in rows.compactMap(\.self).joined() where !seen.contains(character) {
            seen.insert(character)
            letters.append(character)
        }
        return letters
    }

    private static func row(_ codes: [Int64]) -> String? {
        let row = codes.compactMap { Keys.name(for: $0) }
        guard row.count == codes.count,
              Set(row).count == row.count,
              row.allSatisfy({ $0.count == 1 && $0.allSatisfy { $0.isLetter && $0.isASCII } })
        else { return nil }
        return row.joined().lowercased()
    }

    private static func characterTranslations() -> [Int64: String] {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
            .takeRetainedValue(),
            let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> [Int64: String] in
            guard let layout = bytes.baseAddress?
                .assumingMemoryBound(to: UCKeyboardLayout.self) else { return [:] }
            var translated: [Int64: String] = [:]
            for code in Keys.characterCodes {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let error = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                           UInt32(LMGetKbdType()),
                                           UInt32(kUCKeyTranslateNoDeadKeysMask),
                                           &deadKeys, 4, &length, &chars)
                guard error == noErr, length == 1 else { continue }
                translated[code] = String(utf16CodeUnits: chars, count: length)
            }
            return translated
        }
    }
}
