import Foundation
import LodestarCore
import Stoic
import StoicFoundation
import StoicHTTP

extension Backend {
    static let updateFeed = Backend.remote("update-feed")
}

public enum UpdateFeed {
    static let fetch = Backend.updateFeed.readOnly("fetch")

    public static let byteLimit = 4 << 20

    static let attemptTimeout = Duration.seconds(30)

    public static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        return configuration
    }

    public static func client(transport: (any HTTPTransport)? = nil) -> HTTPClient {
        var policy = HTTPPolicy.singleAttempt
        policy.attemptTimeout = attemptTimeout
        policy.maxResponseBytes = byteLimit
        return HTTPClient(
            base: Updater.stableURL, policy: policy,
            transport: transport ?? URLSessionTransport(configuration: sessionConfiguration()),
            label: "update-feed",
        )
    }

    public static func data(from url: URL, client: HTTPClient) async throws -> Data {
        let request = HTTPRequest.get(url, headers: ["User-Agent": "lodestar/\(Lodestar.version)"])
        return try await fetch.perform { _ in
            do {
                let response = try await client.send(request, overrides: HTTPOverrides(attemptTimeout: attemptTimeout))
                return Data(response.body)
            } catch let HTTPError.status(status, _, retryAfter, _, _) {
                throw HTTPFailure(status: status, retryAfter: retryAfter)
            }
        }
    }

    public static func problem(_ error: any Error) -> String {
        guard let error = error as? OperationError<any Error> else { return describe(error) }
        switch error.stop {
        case let .failed(failure): return problem(failure)
        case let .rejected(rejection): return String(describing: rejection)
        case .cancelled: return "cancelled"
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let HTTPError.transport(code, _): String(describing: URLError(code) as any Error)
        case HTTPError.timedOut: String(describing: URLError(.timedOut) as any Error)
        default: String(describing: error)
        }
    }

    struct HTTPFailure: Error, Retryable, CustomStringConvertible {
        let status: Int
        let retryAfter: Duration?

        var retryDecision: RetryDecision {
            switch status {
            case 429, 503:
                retryAfter.map { .retryAfter($0) } ?? (status == 503 ? .retry : .stop)
            case 408, 500, 502, 504:
                .retry
            default:
                .stop
            }
        }

        var description: String {
            Updater.httpProblem(status: status) ?? "HTTP \(status)"
        }
    }
}
