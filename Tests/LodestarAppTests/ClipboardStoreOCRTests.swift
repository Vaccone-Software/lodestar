@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarNavigator
import XCTest

final class ClipboardStoreOCRTests: XCTestCase {
    private var directory: URL!
    private var store: ClipboardStore!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-ocr-\(UUID().uuidString)", isDirectory: true)
        store = SealedFixture.clipboardStore(directory)
    }

    override func tearDown() {
        store.close()
        try? FileManager.default.removeItem(at: directory)
    }

    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private(set) var widest = 0
        private(set) var order: [Int] = []
        let gate = DispatchSemaphore(value: 0)
        let first = DispatchSemaphore(value: 0)
        var holdsFirst = false

        func read(_ data: Data) -> String? {
            let place: Int = lock.withLock {
                running += 1
                widest = max(widest, running)
                order.append(data.count)
                return order.count
            }
            if holdsFirst, place == 1 {
                first.signal()
                gate.wait()
            } else {
                Thread.sleep(forTimeInterval: 0.03)
            }
            lock.withLock { running -= 1 }
            return "says \(data.count)"
        }
    }

    private func copyImage(_ size: Int, recognizing: Bool = true) -> String {
        let bytes = Data(repeating: UInt8(size % 251), count: size)
        let id = ClipboardStore.identity(for: bytes)
        store.record(id: id, kind: .image,
                     items: [.init(plain: nil, natives: [(NSPasteboard.PasteboardType.png.rawValue, bytes)])],
                     imageData: recognizing ? bytes : nil, preview: "image 1×1",
                     sourceBundleID: nil, sourceAppName: nil)
        return id
    }

    private func preview(_ id: String) -> String? {
        store.clips.first { $0.id == id }?.preview
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), what)
    }

    func testABurstOfScreenshotsIsReadOneAtATimeAndEveryCardLearnsItsCaption() {
        let reading = Reading()
        store.readText = reading.read
        let sizes = Array(100 ..< 112)
        let ids = sizes.map { copyImage($0) }
        wait("every card has its caption") {
            ids.allSatisfy { preview($0)?.contains("\n") == true }
        }
        XCTAssertEqual(reading.widest, 1, "one pass of the recognizer at a time")
        XCTAssertEqual(Set(reading.order), Set(sizes), "each image read once")
        for (id, size) in zip(ids, sizes) {
            XCTAssertEqual(preview(id), "image 1×1\nsays \(size)", "the caption belongs to its own card")
        }
    }

    func testTheBacklogIsCaptionedThroughTheSameQueue() {
        let reading = Reading()
        store.readText = reading.read
        let ids = (200 ..< 206).map { copyImage($0, recognizing: false) }
        store.flushIO()
        XCTAssertTrue(ids.allSatisfy { preview($0) == "image 1×1" }, "nothing was read at capture")
        store.captionImagesLackingText()
        wait("the backlog is captioned") { ids.allSatisfy { preview($0)?.contains("\n") == true } }
        XCTAssertEqual(reading.widest, 1)
        XCTAssertEqual(reading.order.count, 6)
    }

    func testAScreenshotCopiedDuringTheBacklogIsNotMadeToWaitForIt() {
        let reading = Reading()
        reading.holdsFirst = true
        store.readText = reading.read
        let backlog = (300 ..< 305).map { copyImage($0, recognizing: false) }
        store.flushIO()
        store.captionImagesLackingText()
        XCTAssertEqual(reading.first.wait(timeout: .now() + 10), .success)
        let fresh = copyImage(999)
        store.flushIO()
        reading.gate.signal()
        wait("everything is captioned") {
            (backlog + [fresh]).allSatisfy { preview($0)?.contains("\n") == true }
        }
        XCTAssertEqual(reading.order.count, 6)
        XCTAssertEqual(reading.order[1], 999, "the fresh copy is read next, ahead of the rest of the backlog")
        XCTAssertEqual(reading.widest, 1)
    }
}
