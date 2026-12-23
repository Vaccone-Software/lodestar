@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarNavigator
import Stoic
import StoicTesting
import XCTest

final class ClipboardStoreThumbnailTests: XCTestCase {
    private var directory: URL!
    private var seeding: ClipboardStore!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-thumbs-\(UUID().uuidString)", isDirectory: true)
        seeding = SealedFixture.clipboardStore(directory)
        seeding.readText = { _ in nil }
    }

    override func tearDown() {
        seeding.close()
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func copyImage(width: Int, thumbnail: Bool = true) -> String {
        let png = Stage.pngData(width: width, height: 20)
        let id = ClipboardStore.identity(for: png)
        seeding.record(id: id, kind: .image,
                       items: [.init(plain: nil, natives: [(NSPasteboard.PasteboardType.png.rawValue, png)])],
                       imageData: thumbnail ? png : nil, preview: Clipboard.imagePreview(width: width, height: 20),
                       sourceBundleID: nil, sourceAppName: nil)
        seeding.flushIO()
        return id
    }

    private func reopened() -> ClipboardStore {
        seeding.close()
        return SealedFixture.clipboardStore(directory)
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertTrue(condition(), what)
    }

    private func advance(_ time: TestClock, by step: Duration) {
        let moved = expectation(description: "the clock moved")
        Task { await time.advance(by: step); moved.fulfill() }
        wait(for: [moved], timeout: 60)
    }

    private func settle(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testAColdThumbnailIsAskedForWithoutWaitingAndArrivesDecoded() throws {
        let time = TestClock()
        try withAmbient({ $0.clock = time.erased }) { try coldThumbnail(time) }
    }

    private func coldThumbnail(_ time: TestClock) throws {
        let id = copyImage(width: 40)
        let store = reopened()
        var arrived = 0
        store.onThumbnail = { arrived += 1 }
        XCTAssertNil(store.thumbnail(for: id), "nothing is read on the asking thread")
        XCTAssertNil(store.thumbnail(for: id))
        wait("the picture arrives") { store.thumbnail(for: id) != nil }
        let image = try XCTUnwrap(store.thumbnail(for: id))
        XCTAssertEqual(image.size, NSSize(width: 40, height: 20), "a thumbnail's points are its pixels")
        XCTAssertEqual(store.decodes, 1, "asked for twice while it was coming, read once")
        let refresh = time.now.advanced(by: .milliseconds(30))
        wait("the strip's refresh is on the clock") { time.pendingDeadlines.contains(refresh) }
        XCTAssertEqual(arrived, 0, "not before its moment")
        advance(time, by: .milliseconds(30))
        wait("and the strip is told") { arrived == 1 }
        advance(time, by: .seconds(1))
        settle()
        XCTAssertEqual(arrived, 1, "told once")
        XCTAssertNotNil(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testAPictureThatCannotBeReadIsAskedForOnce() {
        let id = copyImage(width: 40, thumbnail: false)
        let store = reopened()
        for _ in 0 ..< 5 {
            XCTAssertNil(store.thumbnail(for: id))
        }
        settle(0.3)
        for _ in 0 ..< 5 {
            XCTAssertNil(store.thumbnail(for: id))
        }
        XCTAssertEqual(store.decodes, 1, "a card with no thumbnail is not read again at every redraw")
    }

    func testACardThatWasAskedForBeforeItsThumbnailExistedStillGetsIt() {
        let png = Stage.pngData(width: 30, height: 20)
        let id = ClipboardStore.identity(for: png)
        let store = SealedFixture.clipboardStore(directory)
        store.readText = { _ in nil }
        store.record(id: id, kind: .image,
                     items: [.init(plain: nil, natives: [(NSPasteboard.PasteboardType.png.rawValue, png)])],
                     imageData: png, preview: "image 30×20", sourceBundleID: nil, sourceAppName: nil)
        _ = store.thumbnail(for: id)
        store.flushIO()
        wait("the thumbnail lands, whichever of the two got there first") { store.thumbnail(for: id) != nil }
    }

    func testAStripsWorthOfPicturesIsOneRedraw() {
        let time = TestClock()
        withAmbient({ $0.clock = time.erased }) { stripsWorth(time) }
    }

    private func stripsWorth(_ time: TestClock) {
        let ids = (0 ..< 12).map { copyImage(width: 30 + $0) }
        let store = reopened()
        var redraws = 0
        store.onThumbnail = { redraws += 1 }
        for id in ids {
            _ = store.thumbnail(for: id)
        }
        wait("all twelve arrive") { ids.allSatisfy { store.thumbnail(for: $0) != nil } }
        let refresh = time.now.advanced(by: .milliseconds(30))
        wait("the strip's refresh is on the clock") { time.pendingDeadlines.contains(refresh) }
        XCTAssertEqual(redraws, 0, "not before its moment")
        advance(time, by: .milliseconds(30))
        wait("and the strip is told") { redraws > 0 }
        advance(time, by: .seconds(1))
        settle()
        XCTAssertEqual(redraws, 1, "twelve arrivals, not twelve redraws")
    }

    func testDecodedThumbnailsAreBounded() throws {
        let ids = (0 ..< (ClipboardStore.thumbnailLimit + 12)).map { copyImage(width: 10 + $0) }
        let store = reopened()
        for id in ids {
            _ = store.thumbnail(for: id)
        }
        XCTAssertEqual(store.decodes, ids.count, "every one is asked for")
        let last = try XCTUnwrap(ids.last)
        wait("they are read in turn, so the last to arrive is the end of them", timeout: 60) { store.thumbnail(for: last) != nil }
        XCTAssertEqual(store.cachedThumbnails, ClipboardStore.thumbnailLimit, "the latest are the ones kept")
    }

    func testACardDeletedWhileItsPictureIsBeingReadStaysDeleted() {
        let id = copyImage(width: 40)
        let store = reopened()
        _ = store.thumbnail(for: id)
        store.delete(id)
        settle(0.3)
        XCTAssertEqual(store.cachedThumbnails, 0)
        XCTAssertNil(store.thumbnail(for: id))
    }
}
