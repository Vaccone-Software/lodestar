@testable import LodestarConfig
import XCTest

final class ControlSocketTests: XCTestCase {
    private var socket: ControlSocket!
    private var path: URL!

    override func setUp() {
        super.setUp()
        path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lodestar-test-\(UUID().uuidString.prefix(8)).sock")
        socket = ControlSocket(path: path)
    }

    override func tearDown() {
        socket?.stop()
        socket = nil
        super.tearDown()
    }

    private func ask(_ arguments: [String], timeout: TimeInterval = 5) -> [String: Any]? {
        let answered = expectation(description: "reply")
        var reply: [String: Any]?
        DispatchQueue.global().async {
            reply = ControlSocket.ask(arguments, at: self.path, timeout: 2)
            answered.fulfill()
        }
        wait(for: [answered], timeout: timeout)
        return reply
    }

    func testRoundTrip() {
        socket.handle = { args in ["ok": true, "message": args.joined(separator: "+")] }
        socket.start()
        let reply = ask(["go", "g"])
        XCTAssertEqual(reply?["ok"] as? Bool, true)
        XCTAssertEqual(reply?["message"] as? String, "go+g")
    }

    func testAVerbCanAnswerLater() {
        socket.handle = { _ in ["ok": true, "message": "at once"] }
        socket.handleLater = { args, reply in
            guard args.first == "transcribe" else { return false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                reply(["ok": true, "message": "heard"])
                reply(["ok": true, "message": "again"])
            }
            return true
        }
        socket.start()
        XCTAssertEqual(ask(["transcribe", "a.wav"])?["message"] as? String, "heard")
        XCTAssertEqual(ask(["go", "g"])?["message"] as? String, "at once")
    }

    func testFailureIsCarriedNotThrown() {
        socket.handle = { _ in ["ok": false, "error": "no such thing"] }
        socket.start()
        let reply = ask(["go", "nope"])
        XCTAssertEqual(reply?["ok"] as? Bool, false)
        XCTAssertEqual(reply?["error"] as? String, "no such thing")
    }

    func testArgumentsSurviveSpacesAndUnicode() {
        socket.handle = { args in ["ok": true, "result": args] }
        socket.start()
        let reply = ask(["go", "Proton Mail", "→ ⌫"])
        XCTAssertEqual(reply?["result"] as? [String], ["go", "Proton Mail", "→ ⌫"])
    }

    func testNoServerIsNilNotAHang() {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lodestar-absent-\(UUID().uuidString.prefix(8)).sock")
        XCTAssertNil(ControlSocket.ask(["state"], at: missing, timeout: 1))
    }

    func testStartUnlinksAStaleNode() throws {
        try Data("not a socket".utf8).write(to: path)
        socket.handle = { _ in ["ok": true, "message": "alive"] }
        socket.start()
        XCTAssertEqual(ask(["state"])?["message"] as? String, "alive")
    }

    func testSocketIsNotReadableByAnyoneElse() throws {
        socket.handle = { _ in ["ok": true] }
        socket.start()
        let mode = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions]
        XCTAssertEqual(mode as? NSNumber, 0o600)
    }

    func testGarbageIsRefused() {
        XCTAssertNil(ControlSocket.arguments(from: Data()))
        XCTAssertNil(ControlSocket.arguments(from: Data("not json\n".utf8)))
        XCTAssertNil(ControlSocket.arguments(from: Data("[1,2,3]\n".utf8)))
        XCTAssertNil(ControlSocket.arguments(from: Data("{\"args\":\"go\"}\n".utf8)))
        XCTAssertNil(ControlSocket.arguments(from: Data("{\"args\":[1,2]}\n".utf8)))
        XCTAssertEqual(ControlSocket.arguments(from: Data("{\"args\":[\"go\",\"g\"]}\n".utf8)),
                       ["go", "g"])
    }

    func testSerialClients() {
        var seen = 0
        socket.handle = { _ in seen += 1; return ["ok": true, "message": "\(seen)"] }
        socket.start()
        XCTAssertEqual(ask(["state"])?["message"] as? String, "1")
        XCTAssertEqual(ask(["state"])?["message"] as? String, "2")
        XCTAssertEqual(ask(["state"])?["message"] as? String, "3")
    }

    func testAClientThatHangsUpBeforeItsAnswerDoesNotEndTheProcess() {
        let asked = DispatchSemaphore(value: 0), hungUp = DispatchSemaphore(value: 0)
        socket.handle = { args in
            if args == ["slow"] {
                asked.signal()
                hungUp.wait()
            }
            return ["ok": true, "message": "still here"]
        }
        socket.start()
        let client = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(client, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, size) }
        }
        XCTAssertEqual(connected, 0)
        let request = Data("{\"args\":[\"slow\"]}\n".utf8)
        XCTAssertEqual(request.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }, request.count)
        DispatchQueue.global().async {
            asked.wait()
            close(client)
            hungUp.signal()
        }
        XCTAssertEqual(ask(["state"])?["message"] as? String, "still here",
                       "the answer went to a closed socket, whose SIGPIPE would have ended the process")
    }

    func testStopClosesTheDoorAndTakesTheNodeWithIt() {
        socket.handle = { _ in ["ok": true] }
        socket.start()
        XCTAssertNotNil(ask(["state"]))
        socket.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertNil(ControlSocket.ask(["state"], at: path, timeout: 1))
    }
}
