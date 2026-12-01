import Foundation
import Stoic
import StoicDownloads
import StoicHTTP
import StoicStore

public enum UpdateDownload {
    public static let byteLimit = 1 << 30

    public static let deadline = Duration.seconds(30 * 60)

    public static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    public static func client(transport: (any HTTPTransport)? = nil) -> HTTPClient {
        var policy = HTTPPolicy.singleAttempt
        policy.attemptTimeout = .seconds(30)
        return HTTPClient(
            base: URL(string: "https://github.com")!, policy: policy,
            transport: transport ?? URLSessionTransport(configuration: sessionConfiguration()),
            headers: ["User-Agent": "lodestar/\(Lodestar.version)"], label: "update-download")
    }

    public static func digest(of release: Updater.Release) -> ContentDigest? {
        guard let text = release.zipDigest, text.hasPrefix("sha256:") else { return nil }
        return try? .sha256(String(text.dropFirst("sha256:".count)))
    }

    public static func problem(_ error: any Error, release: Updater.Release) -> String {
        if let error = error as? DownloadError, case .digestMismatch(let expected, let actual, _) = error {
            return "the zip is \(actual), and GitHub says \(release.zipName) is \(expected.hex): it is not installed"
        }
        return String(describing: error)
    }

    @discardableResult
    public static func fetch(
        _ release: Updater.Release, to destination: URL, client: HTTPClient = client(),
        fileSystem: any FileSystem = PosixFileSystem(), policy: DownloadPolicy = .standard,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DownloadResult {
        guard let url = URL(string: release.zipURL) else { throw URLError(.badURL) }
        let download = Download(
            url, to: destination.path, digest: digest(of: release), byteLimit: byteLimit)
        let downloader = Downloader(client: client, fileSystem: fileSystem, policy: policy, label: "update-download")
        return try await withDeadline(.after(deadline)) {
            try await downloader.download(download) { report in
                guard report.phase == .downloading, let progress else { return }
                guard let fraction = report.fraction else { return }
                progress(fraction)
            }
        }
    }
}
