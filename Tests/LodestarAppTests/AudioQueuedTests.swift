@testable import LodestarDraft
import XCTest

final class AudioQueuedTests: XCTestCase {
    func testWaitingCountsTheBuffersNotYetTakenByTheRecognizer() async {
        let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(4))
        XCTAssertEqual(continuation.yield(1).queued(limit: 4), .waiting(1))
        XCTAssertEqual(continuation.yield(2).queued(limit: 4), .waiting(2))
        XCTAssertEqual(continuation.yield(3).queued(limit: 4), .waiting(3))
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        _ = await iterator.next()
        XCTAssertEqual(continuation.yield(4).queued(limit: 4), .waiting(2))
    }

    func testAFullQueueDropsAndAFinishedOneWaitsOnNothing() {
        let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(2))
        _ = continuation.yield(1)
        _ = continuation.yield(2)
        XCTAssertEqual(continuation.yield(3).queued(limit: 2), .dropped)
        continuation.finish()
        XCTAssertEqual(continuation.yield(4).queued(limit: 2), .waiting(0))
        withExtendedLifetime(stream) {}
    }
}
