import Foundation
import LodestarCore
import Stoic
import StoicHTTP

public struct Feedback: Equatable, Codable, Sendable {
    public static let site = URL(string: "https://lodestar.vaccone.software")!
    public static let path = "/api/feedback"
    public static let endpoint = site.appendingPathComponent("api/feedback")
    public static let originHeader = ("x-lodestar-feedback", "1")

    public static let attemptTimeout = Duration.seconds(20)

    public static let messageLimit = 10000
    public static let diagnosticsLimit = 60000

    public var message: String
    public var replyTo: String
    public var version: String
    public var macos: String
    public var diagnostics: String?

    public init(message: String, replyTo: String = "", version: String = Lodestar.version,
                macos: String = Feedback.macosVersion, diagnostics: String? = nil)
    {
        self.message = message
        self.replyTo = replyTo
        self.version = version
        self.macos = macos
        self.diagnostics = diagnostics
    }

    public static var macosVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    public enum Problem: Equatable {
        case empty
        case tooLong
        case replyAddress

        public var sentence: String {
            switch self {
            case .empty: "Write a few words first."
            case .tooLong: "That is longer than a note can be. Trim it a little."
            case .replyAddress: "That reply address does not look like an email address."
            }
        }
    }

    public var problem: Problem? {
        let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty {
            return .empty
        }
        if body.count > Self.messageLimit {
            return .tooLong
        }
        let reply = replyTo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reply.isEmpty, !Self.looksLikeAddress(reply) {
            return .replyAddress
        }
        return nil
    }

    public static func looksLikeAddress(_ text: String) -> Bool {
        text.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }

    public var payload: Data {
        var object: [String: String] = [
            "message": message.trimmingCharacters(in: .whitespacesAndNewlines),
            "version": version,
            "macos": macos,
        ]
        let reply = replyTo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reply.isEmpty {
            object["replyTo"] = reply
        }
        if let diagnostics, !diagnostics.isEmpty {
            object["diagnostics"] = String(diagnostics.suffix(Self.diagnosticsLimit))
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public var httpRequest: HTTPRequest {
        .post(Self.path, body: [UInt8](payload), contentType: "application/json",
              headers: [Self.originHeader.0: Self.originHeader.1])
    }

    public static func client(transport: any HTTPTransport = URLSessionTransport()) -> HTTPClient {
        var policy = HTTPPolicy.singleAttempt
        policy.attemptTimeout = attemptTimeout
        return HTTPClient(base: site, policy: policy, transport: transport, label: "feedback")
    }

    public var clipboardCopy: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n(Lodestar \(version), macOS \(macos))"
    }
}
