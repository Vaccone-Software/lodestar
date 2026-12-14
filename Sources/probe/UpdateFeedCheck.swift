import Foundation
import LodestarConfig
import LodestarCore
import Synchronization

func runUpdateFeed() -> Never {
    let done = DispatchSemaphore(value: 0)
    let failed = Flag()
    Task {
        let client = UpdateFeed.client()
        let channels: [(String, URL, Updater.Channel)] = [
            ("stable", Updater.stableURL, .stable),
            ("preview", Updater.previewURL, .preview),
        ]
        for (name, url, channel) in channels {
            do {
                let data = try await UpdateFeed.data(from: url, client: client)
                if let release = Updater.parse(data, channel: channel) {
                    print("✓ \(name): \(release.tag) (\(data.count) bytes from \(url.host ?? "?"))")
                } else {
                    print("✕ \(name): \(data.count) bytes from \(url.host ?? "?") that name no release")
                    failed.set()
                }
            } catch {
                print("✕ \(name): \(UpdateFeed.problem(error))")
                failed.set()
            }
        }
        done.signal()
    }
    done.wait()
    exit(failed.isSet ? 1 : 0)
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    func set() {
        value.withLock { $0 = true }
    }

    var isSet: Bool {
        value.withLock { $0 }
    }
}
