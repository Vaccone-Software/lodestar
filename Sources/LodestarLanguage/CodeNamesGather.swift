import Foundation
import LodestarCore
import LodestarText
import StoicProcess

extension CodeNames {
    public static let sourceExtensions: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "mjs", "py", "go", "rs", "kt",
                                                       "java", "rb", "m", "mm", "h", "c", "cc", "cpp", "cs", "php", "scala",
                                                       "dart", "lua", "ex", "exs", "zig", "vue", "svelte"]
    static let declaration = try! NSRegularExpression(pattern:
        #"\b(?:class|struct|enum|protocol|extension|actor|func|var|let|interface|type|def|fn|const|function|record|trait|impl|module|object)\s+([A-Za-z_][A-Za-z0-9_]{3,})"#)

    public static func gather(_ root: URL) -> [String] {
        let files = git(root, ["ls-files", "-z"]).split(separator: "\0").map(String.init)
        var names: [String] = []
        var seen = Set<String>()
        func add(_ name: String) {
            if seen.insert(name).inserted {
                names.append(name)
            }
        }
        for path in files {
            add((path as NSString).lastPathComponent)
        }
        for branch in git(root, ["branch", "--format=%(refname:short)"]).split(separator: "\n") {
            add(String(branch))
        }
        var counts: [String: Int] = [:]
        var bytes = 0
        for path in files where sourceExtensions.contains((path as NSString).pathExtension.lowercased()) {
            guard bytes < 30_000_000,
                  let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { continue }
            bytes += text.utf8.count
            let ns = text as NSString
            for match in declaration.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                counts[ns.substring(with: match.range(at: 1)), default: 0] += 1
            }
        }
        for (name, _) in counts.sorted(by: { $0.value > $1.value }).prefix(15000) {
            add(name)
        }
        return names
    }

    static func git(_ root: URL, _ arguments: [String]) -> String {
        let command = Command("/usr/bin/git", ["-C", root.path] + arguments,
                              environment: Programs.environment, errors: .discard)
        guard case let .success(result) = Programs.runBlocking(command, timeout: gitDeadline, keepingLast: gitOutputLimit),
              result.succeeded, !result.outputTruncated else { return "" }
        return result.outputText
    }

    static let gitDeadline: Duration = .seconds(20)
    static let gitOutputLimit = 64 * 1024 * 1024
}
