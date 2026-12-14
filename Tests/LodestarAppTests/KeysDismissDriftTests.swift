import XCTest

final class KeysDismissDriftTests: XCTestCase {
    private let releases = ["keys.hide()", "keys?.removeFromSuperview()",
                            "keysView = nil", "keys = nil"]

    func testEverySurfaceWithKeysDropsThemWhenItHides() throws {
        let files = SourceTree.swiftFiles(in: SourceTree.app)
        XCTAssertGreaterThan(files.count, 120, "the app's sources were found")
        var scanned: [String] = []
        var offenders: [String] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("BarKeys()") || source.contains("keysShown"), source.contains("func hide() {") else { continue }
            let name = file.lastPathComponent
            scanned.append(name)
            guard let start = source.range(of: "func hide() {") else { continue }
            let body = source[start.upperBound...].prefix(400)
            if !releases.contains(where: { body.contains($0) }) {
                offenders.append(name)
            }
        }
        XCTAssertFalse(scanned.isEmpty, "the scan found no keyed surfaces, so it proves nothing")
        XCTAssertEqual(offenders, [],
                       "these hide without dropping their keys, so they come back showing them")
    }
}
