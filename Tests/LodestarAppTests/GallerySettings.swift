import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

enum GallerySettings {
    static func controller() -> SettingsController {
        let settings = SettingsController()
        var config = Config()
        config.graph = Stage.graph()
        settings.config = config
        settings.machineState = {
            var state = SettingsModel.MachineState(
                accessibility: "Granted", screenRecording: "Not asked yet", calendars: "Granted",
                browserRole: "Brave holds the role.",
                detectedProfiles: [
                    .init(browser: "brave", browserLabel: "Brave", name: "Personal"),
                    .init(browser: "brave", browserLabel: "Brave", name: "Work"),
                    .init(browser: "chrome", browserLabel: "Chrome", name: "Default"),
                ],
            )
            state.inputDevices = ["MacBook Pro Microphone", "CalDigit Thunderbolt 3 Audio"]
            state.defaultInput = "MacBook Pro Microphone"
            state.keyboards = [.init(id: "1452:834:0", name: "Apple Internal Keyboard", builtIn: true, attached: true),
                               .init(id: "1:2:3", name: "Moonlander", builtIn: false, attached: true)]
            state.editorModels = "It runs on a model on this Mac (2.6 GB)"
            state.draftModels = "It runs on models on this Mac"
            state.isDark = Tone.systemDark
            return state
        }
        settings.attachedKeyboards = { settings.machineState().keyboards }
        settings.appChoices = { [("Safari", "com.apple.Safari"), ("Notes", "com.apple.Notes")] }
        return settings
    }

    static func window(look _: GalleryLook, _ stage: @escaping (SettingsController) -> Void) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen) {
            try GalleryHost.surface(made: {
                let settings = controller()
                stage(settings)
                return [settings]
            }, where: { $0 is KeyablePanel }, frame: Stage.screen(1000, 680))
        }
    }

    static var shots: [GalleryShot] {
        func settings(_ state: String, looks: [GalleryLook] = GalleryLook.all,
                      _ stage: @escaping (SettingsController) -> Void) -> GalleryShot
        {
            GalleryShot(surface: "settings", state: state, looks: looks) { look in
                try window(look: look, stage)
            }
        }
        var all: [GalleryShot] = [settings("overview") { $0.renderForTesting(place: nil) }]
        for (index, name) in SettingsModel.placeNames.enumerated() {
            all.append(settings(name.lowercased(), looks: GalleryLook.all) {
                $0.renderForTesting(place: index)
            })
        }
        for page in [SettingsModel.keyboardsPage, SettingsModel.wordsPage] {
            all.append(settings("page-" + page.lowercased()) {
                $0.renderForTesting(place: SettingsModel.placeIndex(page == SettingsModel.wordsPage ? "Write" : "General"))
                $0.openForTesting(page: page)
            })
        }
        all.append(settings("landing-row") {
            $0.landForTesting(place: SettingsModel.placeIndex("Keep")!, row: 1)
        })
        all.append(settings("routing-profile-gone") {
            var config = $0.config
            config.webRoutes = ["acme.dev": "brave:Work", "example.com": "chrome:Old Job"]
            $0.config = config
            $0.renderForTesting(place: SettingsModel.placeIndex("Routing"))
            $0.editEntryForTesting(kind: .routes, key: "example.com")
            let field = $0.viewsForTesting(of: NSTextField.self).first { $0.stringValue == "example.com" }
            field?.window?.layoutIfNeeded()
            field.map { _ = $0.scrollToVisible($0.bounds.insetBy(dx: 0, dy: -Grid.column)) }
        })
        all.append(settings("search-empty") {
            $0.renderForTesting(place: nil)
            $0.searchForTesting("")
        })
        all.append(settings("search-clipboard") {
            $0.renderForTesting(place: nil)
            $0.searchForTesting("clipboard")
        })
        return all
    }
}
