import ApplicationServices
import Foundation
import LodestarCore
import LodestarLanguage
import LodestarText
import LodestarWindows
import Stoic
import Synchronization

package enum RepoNames {
    static let codeApps: Set<String> = [
        "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.apple.dt.Xcode",
        "com.panic.Nova", "com.sublimetext.4", "com.jetbrains.intellij", "com.exafunction.windsurf",
    ]

    package static func repository(pid: pid_t, bundleID: String?) -> URL? {
        guard let bundleID, codeApps.contains(bundleID) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = AX.element(app, kAXFocusedWindowAttribute as String),
              let document = AX.string(window, kAXDocumentAttribute as String),
              let url = URL(string: document), url.isFileURL else { return nil }
        var folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for _ in 0 ..< 12 {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                return folder
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path || folder.standardizedFileURL.path == home {
                return nil
            }
            folder = parent
        }
        return nil
    }

    private static let cache = Mutex<[String: (at: AnyClock.Instant, index: CodeNames.Index)]>([:])
    private static let freshFor: Duration = .seconds(600)

    static func index(for root: URL, done: @escaping (CodeNames.Index?) -> Void) {
        let clock = Ambient.current.clock
        let cached = cache.withLock { $0[root.path] }
        if let cached, cached.at.duration(to: clock.now) < freshFor {
            done(cached.index); return
        }
        DispatchQueue.global(qos: .utility).async {
            let began = ContinuousClock.now
            let names = CodeNames.gather(root)
            let index = CodeNames.Index(names: names, pronouncer: DictationLexicon.pronouncer)
            cache.withLock { $0[root.path] = (clock.now, index) }
            Log.info("draft", ["code names": index.count, "repository": root.lastPathComponent,
                               "ms": Int(began.secondsElapsed * 1000)])
            DispatchQueue.main.async { done(index) }
        }
    }
}
