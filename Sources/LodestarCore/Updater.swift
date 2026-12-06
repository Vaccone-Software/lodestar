import Foundation
import Stoic
import StoicStore

public enum Updater {
    public struct Release: Hashable, Sendable, Codable {
        public let tag: String
        public let version: [Int]
        public let zipName: String
        public let zipURL: String
        public let zipDigest: String?

        public init(tag: String, version: [Int], zipName: String, zipURL: String, zipDigest: String? = nil) {
            self.tag = tag
            self.version = version
            self.zipName = zipName
            self.zipURL = zipURL
            self.zipDigest = zipDigest
        }
    }

    public enum Channel: String, CaseIterable, Hashable, Sendable, Codable {
        case stable, preview
    }

    public static let stableURL = URL(string: "https://lodestar.vaccone.software/api/stable")!
    public static let previewURL = URL(string: Lodestar.repository
        .replacingOccurrences(of: "https://github.com/", with: "https://api.github.com/repos/")
        + "/releases?per_page=10")!

    static let downloads = Lodestar.repository + "/releases/download/"

    public static func parse(_ data: Data, channel: Channel) -> Release? {
        switch channel {
        case .preview: parseFeed(data)
        case .stable: parseStable(data)
        }
    }

    public static func parseStable(_ data: Data) -> Release? {
        struct Zip: Decodable {
            let name: String
            let url: String
            let digest: String?
        }
        struct Answer: Decodable {
            let tag: String
            let version: String
            let zip: Zip
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
              let version = parseVersion(answer.version),
              answer.tag == "v" + answer.version,
              answer.zip.name == "lodestar-\(answer.version).zip",
              answer.zip.url == downloads + answer.tag + "/" + answer.zip.name
        else { return nil }
        return Release(tag: answer.tag, version: version, zipName: answer.zip.name, zipURL: answer.zip.url,
                       zipDigest: answer.zip.digest)
    }

    /// Never releases/latest: GitHub excludes prereleases from it.
    public static func parseFeed(_ data: Data) -> Release? {
        releases(in: data).first
    }

    static func releases(in data: Data) -> [Release] {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let digest: String?
        }
        struct Entry: Decodable {
            let tag_name: String
            let draft: Bool?
            let assets: [Asset]?
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.compactMap { entry in
            guard entry.draft != true, let version = parseVersion(entry.tag_name),
                  let zip = (entry.assets ?? []).first(where: {
                      $0.name.hasPrefix("lodestar-") && $0.name.hasSuffix(".zip")
                  }) else { return nil }
            return Release(tag: entry.tag_name, version: version,
                           zipName: zip.name, zipURL: zip.browser_download_url, zipDigest: zip.digest)
        }
    }

    public static let retrySchedule: BoundedSchedule =
        Schedule.delays([.seconds(15 * 60), .seconds(60 * 60)]).jittered(.equal)

    public static func retryDelay(afterFailures failures: Int, seed: UInt64) -> Duration? {
        guard failures >= 1 else { return nil }
        var stepper = retrySchedule.makeStepper(random: RandomSource.seeded(seed).generator())
        var delay: Duration?
        for _ in 0 ..< failures {
            delay = stepper.next(elapsed: .zero)
            if delay == nil {
                return nil
            }
        }
        return delay
    }

    public static func writeMarker(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try DurableFile.acceptingUnknownDurability(of: url.lastPathComponent) {
            try AtomicFile(options: .init(envelope: false)).write(Array(text.utf8), to: url.path)
        }
    }

    public static func httpProblem(status: Int?) -> String? {
        guard let status else { return nil }
        switch status {
        case 200 ..< 300: return nil
        case 403, 429: return "HTTP \(status), GitHub's rate limit"
        default: return "HTTP \(status)"
        }
    }

    public static func isInstalled(bundlePath: String, home: String) -> Bool {
        (bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/"))
            && bundlePath.hasSuffix("lodestar.app")
            && !bundlePath.contains("/AppTranslocation/")
    }

    public static func parseVersion(_ string: String) -> [Int]? {
        let trimmed = string.hasPrefix("v") ? String(string.dropFirst()) : string
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap(\.self)
    }

    public static func isNewer(_ remote: [Int], than local: [Int]) -> Bool {
        for i in 0 ..< max(remote.count, local.count) {
            let r = i < remote.count ? remote[i] : 0
            let l = i < local.count ? local[i] : 0
            if r != l {
                return r > l
            }
        }
        return false
    }

    public static func lastSignOfLife(engineActivity: Date, humanInput: Date,
                                      systemIdleSeconds: TimeInterval?, now: Date) -> Date
    {
        var latest = max(engineActivity, humanInput)
        if let idle = systemIdleSeconds, idle.isFinite, idle >= 0 {
            latest = max(latest, now.addingTimeInterval(-idle))
        }
        return latest
    }

    public static func mayApply(engineQuiet: Bool, secondsSinceActivity: TimeInterval,
                                minimumQuiet: TimeInterval = 600) -> Bool
    {
        engineQuiet && secondsSinceActivity >= minimumQuiet
    }

    public static func shouldOffer(_ release: Release, refusedTag: String?) -> Bool {
        guard let refusedTag, let refused = parseVersion(refusedTag) else { return true }
        return !sameVersion(release.version, refused)
    }

    public static func incompatibility(architectures: Set<String>, minimumSystem: String?,
                                       appleSilicon: Bool, system: OperatingSystemVersion) -> String?
    {
        var needs: [String] = []
        let runs = appleSilicon ? !architectures.isDisjoint(with: ["arm64", "x86_64"])
            : architectures.contains("x86_64")
        if !runs {
            needs.append("a Mac with Apple silicon")
        }
        if let minimumSystem, let wanted = parseVersion(minimumSystem),
           isNewer(wanted, than: [system.majorVersion, system.minorVersion, system.patchVersion])
        {
            let shown = wanted.count > 1 && wanted[1] == 0 ? "\(wanted[0])" : minimumSystem
            needs.append("macOS \(shown)")
        }
        return needs.isEmpty ? nil : "needs " + needs.joined(separator: " and ")
    }

    public static func sameVersion(_ a: [Int], _ b: [Int]) -> Bool {
        !isNewer(a, than: b) && !isNewer(b, than: a)
    }
}
