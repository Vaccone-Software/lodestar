import AppKit
import LodestarCore

package enum Sounds {
    package enum Cue: String {
        case listening = "Listening"
        case landed = "Landed"
    }

    package static var play: (Cue) -> Void = defaultPlay
    private static var defaultPlay: (Cue) -> Void {
        TestRun.active ? { _ in } : playThroughSpeakers
    }

    static func reset() {
        play = defaultPlay
    }

    static let playThroughSpeakers: (Cue) -> Void = { cue in
        guard let sound = loaded[cue] ?? load(cue) else {
            Log.info("draft", ["sound": cue.rawValue, "missing": true])
            return
        }
        loaded[cue] = sound
        sound.stop()
        sound.play()
        Log.info("draft", ["sound": cue.rawValue])
    }

    private static var loaded: [Cue: NSSound] = [:]

    private static func load(_ cue: Cue) -> NSSound? {
        url(for: cue).flatMap { NSSound(contentsOf: $0, byReference: true) }
    }

    static func url(for cue: Cue) -> URL? {
        if let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "aiff") {
            return url
        }
        #if DEBUG
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let dev = root.appendingPathComponent("packaging/\(cue.rawValue).aiff")
            if FileManager.default.fileExists(atPath: dev.path) {
                return dev
            }
        #endif
        return nil
    }
}
