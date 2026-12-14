import AppKit
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarText
import XCTest

enum LeakRegistry {
    static let watched: [Watched] = LeakGuard.core + [
        .closure("BarTheme.accentColor", \BarTheme.Type.accentColor) { shown($0()) },
        .closure("Accessibility.reduceMotion", \Accessibility.Type.reduceMotion) { "\($0())" },
        .closure("Accessibility.increaseContrast", \Accessibility.Type.increaseContrast) { "\($0())" },
        .value("FileSense.deadline", \FileSense.Type.deadline),
        .value("ClipboardStore.deletionDelay", \ClipboardStore.Type.deletionDelay),
        .value("ClipboardStore.foldDelay", \ClipboardStore.Type.foldDelay),
        .value("ClipboardStore.prunePeriod", \ClipboardStore.Type.prunePeriod),
        .value("ClipboardController.presenceDeadline", \ClipboardController.Type.presenceDeadline),
        .object("DictationLexicon.given", \DictationLexicon.Type.given),
        Watched("NSApplication.appearance", read: { NSApp?.appearance?.name.rawValue },
                write: { NSApp?.appearance = $0.flatMap { NSAppearance(named: NSAppearance.Name($0)) } }, same: ==),
        Watched("EyeComfortState", read: { EyeComfortState.shared.enabled ? EyeComfortState.shared.level : nil },
                write: { EyeComfortState.shared.set(enabled: $0 != nil, level: $0 ?? 1) }, same: ==),
    ]

    static func pinEnvironment() {
        Accessibility.reduceMotion = { false }
        Accessibility.increaseContrast = { false }
        NSApplication.shared.appearance = suiteAppearance
        DisplayScale.pin()
    }

    static var suiteAppearance: NSAppearance? {
        let light = UserDefaults.standard.bool(forKey: "NSRequiresAquaSystemAppearance")
        return NSAppearance(named: light ? .aqua : .darkAqua)
    }

    static func installFixtures() {
        let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("packaging")
        CommonWords.frequentListURL = packaging.appendingPathComponent("common-words.txt")
        DictationLexicon.given = (try? String(contentsOf: packaging.appendingPathComponent("cmudict.dict"), encoding: .utf8))
            .map { Pronouncer(cmu: $0) } ?? Pronouncer()
    }

    private static func shown(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return String(format: "sRGB %.3f %.3f %.3f", rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }
}
