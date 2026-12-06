import Foundation
import Synchronization
import XCTest

enum PoolWatch {
    static let patience: TimeInterval = 8

    private static let priorities: [(name: String, priority: TaskPriority)] = [
        ("user-initiated", .userInitiated), ("medium", .medium), ("utility", .utility), ("background", .background),
    ]

    private struct State {
        var askedAt: [String: Date] = [:]
        var sampled = false
        var running = ""
    }

    private static let state = Mutex(State())
    private static let queue = DispatchQueue(label: "lodestar.tests.pool-watch", qos: .userInteractive)
    private nonisolated(unsafe) static var timer: DispatchSourceTimer?
    private nonisolated(unsafe) static var observer: Observer?

    static func install() {
        queue.async {
            guard timer == nil else { return }
            let made = DispatchSource.makeTimerSource(queue: queue)
            made.schedule(deadline: .now() + 1, repeating: 1)
            made.setEventHandler { beat() }
            made.resume()
            timer = made
        }
        DispatchQueue.main.async {
            guard observer == nil else { return }
            let made = Observer()
            XCTestObservationCenter.shared.addTestObserver(made)
            observer = made
        }
    }

    private static func beat() {
        let now = Date()
        for (name, priority) in priorities {
            let starved: (since: Date, test: String)? = state.withLock { state in
                guard let asked = state.askedAt[name], now.timeIntervalSince(asked) >= patience, !state.sampled else { return nil }
                state.sampled = true
                return (asked, state.running)
            }
            if let starved {
                sample(priority: name, since: starved.since, test: starved.test)
            }
            let ask = state.withLock { state -> Bool in
                guard state.askedAt[name] == nil else { return false }
                state.askedAt[name] = now
                return true
            }
            if ask {
                Task(priority: priority) { state.withLock { $0.askedAt[name] = nil } }
            }
        }
    }

    private static func sample(priority: String, since: Date, test: String) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/test-shards", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("pool-starved-\(pid).txt")
        let waited = Int(Date().timeIntervalSince(since))
        let line = "POOL-STARVED: a \(priority) task waited \(waited) s for a thread of the cooperative pool"
            + " during \(test.isEmpty ? "no test" : test); every thread's stack is in \(file.path)\n"
        FileHandle.standardError.write(Data(line.utf8))
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(pid)", "2", "-file", file.path]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        try? sampler.run()
    }

    private final class Observer: NSObject, XCTestObservation {
        func testCaseWillStart(_ testCase: XCTestCase) {
            let name = testCase.name
            PoolWatch.state.withLock { $0.running = name }
        }
    }
}

@section("__DATA,__mod_init_func")
@used
private let installPoolWatch: @convention(c) () -> Void = { PoolWatch.install() }
