import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import Stoic
import StoicHTTP
import StoicTesting
import XCTest

@MainActor
final class FeedbackRig {
    static let thanks = ScriptedTransport.Step.json(#"{"ok":true}"#)
    static let offline = ScriptedTransport.Step.failure(.notConnectedToInternet)

    let directory: URL
    let transport = ScriptedTransport()
    let board = NSPasteboard(name: NSPasteboard.Name("lodestar.tests.feedback.\(UUID().uuidString)"))
    let queue: FeedbackQueue
    let controller: FeedbackController

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-feedback-\(UUID().uuidString)", isDirectory: true)
        queue = FeedbackQueue(directory: self.directory, client: Feedback.client(transport: transport))
        controller = FeedbackController(queue: queue)
        controller.pasteboard = board
        controller.report = { "REPORT" }
        board.clearContents()
    }

    func script(_ steps: [ScriptedTransport.Step]) {
        transport.on(.post(Feedback.path, body: [], contentType: "application/json"), respond: steps)
    }

    func send(_ message: String, replyTo: String = "", attachReport: Bool = false) async {
        controller.fill(message: message, replyTo: replyTo, attachReport: attachReport)
        controller.pressSend()
        await controller.settled()
    }

    func body(_ index: Int = 0) -> [String: String] {
        guard let bytes = transport.requests[index].body else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: String] ?? [:]
    }

    func key(_ index: Int = 0) -> String? {
        transport.requests[index].headers["Idempotency-Key"]
    }

    var messages: [String] {
        (0 ..< transport.requestCount).map { body($0)["message"] ?? "" }
    }

    func tick(to deadline: TestClock.Instant, on clock: TestClock,
              file: StaticString = #filePath, line: UInt = #line) async
    {
        let before = await queue.runsEnded
        await clock.advance(to: deadline)
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while await queue.runsEnded == before {
            guard ContinuousClock.now < limit else {
                return XCTFail("the run the tick started did not end", file: file, line: line)
            }
            await Task.yield()
        }
        await clock.waitForSleepers(filePath: "\(file)", line: Int(line))
    }

    func shutdown() async {
        await queue.shutdown()
        controller.close()
        board.releaseGlobally()
    }

    static func run(directory: URL? = nil, _ body: (FeedbackRig, TestClock) async throws -> Void) async throws {
        let clock = TestClock()
        try await withTestAmbient(clock: clock) {
            let rig = FeedbackRig(directory: directory)
            defer {
                if directory == nil {
                    try? FileManager.default.removeItem(at: rig.directory)
                }
            }
            rig.controller.show()
            do {
                try await body(rig, clock)
            } catch {
                await rig.shutdown()
                throw error
            }
            await rig.shutdown()
        }
    }
}
