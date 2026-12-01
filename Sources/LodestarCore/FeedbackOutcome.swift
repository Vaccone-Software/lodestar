import Foundation
import StoicHTTP

public enum FeedbackOutcome: Equatable, Sendable {
    case delivered
    case refused
    case unsent(Reason)

    public enum Reason: Equatable, Sendable {
        case network
        case timeout
        case status(Int)
        case unrecognized

        public var word: String {
            switch self {
            case .network: "network"
            case .timeout: "timeout"
            case .status(let code): "status_\(code)"
            case .unrecognized: "unrecognized"
            }
        }
    }

    public var word: String {
        switch self {
        case .delivered: "delivered"
        case .refused: "refused"
        case .unsent(let reason): "unsent_\(reason.word)"
        }
    }

    public static func classify(_ response: HTTPResponse) -> FeedbackOutcome {
        guard response.status == 200 else { return .unsent(.status(response.status)) }
        struct Answer: Decodable { let ok: Bool }
        let answer = try? JSONDecoder().decode(Answer.self, from: Data(response.body))
        return answer?.ok == true ? .delivered : .unsent(.unrecognized)
    }

    public static func classify(_ error: any Error) -> FeedbackOutcome {
        guard let error = error as? HTTPError else { return .unsent(.network) }
        switch error {
        case .status(400, _, _, _, _): return .refused
        case .status(let code, _, _, _, _): return .unsent(.status(code))
        case .timedOut: return .unsent(.timeout)
        case .transport: return .unsent(.network)
        case .responseTooLarge, .decoding, .rejected, .reauthenticationFailed, .redirectRefused,
             .authenticationFailed:
            return .unsent(.unrecognized)
        }
    }
}
