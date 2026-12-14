import Foundation
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarEars
import XCTest

final class LiveEarTests: XCTestCase {
    private actor Recognizer: LiveRecognizer {
        private var take = 0
        private var loaded = false
        private(set) var fed: [Int] = []

        func load() async throws {
            loaded = true
        }

        func warm() async throws {}

        func unload() {
            loaded = false
        }

        func reset() throws -> Int {
            take += 1
            return take
        }

        func feed(_: [Float], take asked: Int) async throws -> (tokens: [NemotronStream.Token], chunks: Int)? {
            guard asked == take else { return nil }
            guard loaded else { throw NemotronStream.Failure.notLoaded }
            fed.append(asked)
            return ([], 0)
        }

        func finish(take asked: Int) async throws -> [NemotronStream.Token]? {
            guard asked == take else { return nil }
            guard loaded else { throw NemotronStream.Failure.notLoaded }
            return []
        }
    }

    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int {
            lock.withLock { _value }
        }

        func add() {
            lock.withLock { _value += 1 }
        }
    }

    func testAStaleTakesSamplesAreRefusedByTheStreamItself() async throws {
        let stream = NemotronStream(folder: FileManager.default.temporaryDirectory)
        let stale = try await stream.feed([0.1, 0.2], take: 7)
        XCTAssertNil(stale, "another take's samples never reach this one")
        do {
            _ = try await stream.feed([0.1, 0.2], take: 0)
            XCTFail("the current take is fed, and there is no model")
        } catch {}
    }

    func testATakeWhoseEarIsLetGoLearnsItIsLost() async throws {
        let recognizer = Recognizer()
        let live = LiveEar(stream: recognizer)
        await live.prepare()
        let begun = await live.begin()
        let id = try XCTUnwrap(begun)
        await live.unload()
        let (samples, continuation) = AsyncStream<[Float]>.makeStream()
        continuation.yield([Float](repeating: 0.1, count: 1600))
        continuation.yield([Float](repeating: 0.1, count: 1600))
        continuation.finish()
        let lost = Count()
        await live.hear(id, from: samples, onVolatile: { _ in }, onSettled: { _ in }, onLost: { lost.add() })
        XCTAssertEqual(lost.value, 1, "not deaf with a moving meter: the take is told, once")
        let fed = await recognizer.fed
        XCTAssertEqual(fed, [])
    }
}
