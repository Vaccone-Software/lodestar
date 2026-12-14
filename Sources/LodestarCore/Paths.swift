import Foundation

public enum Paths {
    private static let home = TestRun.active ? TestRun.home : FileManager.default.homeDirectoryForCurrentUser

    public static var userHome: URL {
        home
    }

    public static let config = home.appendingPathComponent(".config/lodestar", isDirectory: true)

    public static let data = home.appendingPathComponent(".local/share/lodestar", isDirectory: true)

    public static let clipboard = data.appendingPathComponent("clipboard", isDirectory: true)

    public static let feedbackOutbox = data.appendingPathComponent("feedback-outbox", isDirectory: true)

    /// Stays in ~/.config: the previous release's update watchdog polls this exact path.
    public static let pidFile = config.appendingPathComponent("lodestar.pid")

    public static let lockFile = data.appendingPathComponent("lodestar.lock")
    public static let update = config.appendingPathComponent("update", isDirectory: true)

    public static func prepare(sweepingOn queue: DispatchQueue? = .global(qos: .utility)) {
        let fm = FileManager.default
        Log.attempt("paths: could not make the config folder") {
            try fm.createDirectory(at: config, withIntermediateDirectories: true)
        }
        Log.attempt("paths: could not make the data folder") {
            try fm.createDirectory(
                at: data, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700],
            )
        }
        // createDirectory leaves an existing directory's mode alone, so the mode is checked every launch.
        if !narrow(data.path, to: 0o700) {
            Log.error("paths: could not make the data folder owner-only")
        }
        guard let queue, sweepIsDue() else { return }
        queue.async { sweep() }
    }

    public static let sweptMarker = data.appendingPathComponent("swept-build")

    public static let modelFolderName = "ears"

    package static let keysFolderName = "keys"

    package static let pointerFolderName = "pointer"

    package static let stateSealedName = "state.sealed"

    static func sweepIsDue() -> Bool {
        (try? String(contentsOf: sweptMarker, encoding: .utf8)) != Build.id
    }

    static func sweep() {
        let fm = FileManager.default
        var directory = data
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        Log.attempt("paths: could not clear the backup exclusion from the data folder") {
            try directory.setResourceValues(values)
        }
        for name in (try? fm.contentsOfDirectory(atPath: data.path)) ?? [] where isBehavioral(name) {
            excludeFromBackup(data.appendingPathComponent(name))
        }
        excludeFromBackup(clipboard)
        OwnerOnly.tighten(data, skipping: [modelFolderName])
        for sub in [keysFolderName, pointerFolderName] {
            let folder = data.appendingPathComponent(sub, isDirectory: true)
            guard fm.fileExists(atPath: folder.path) else { continue }
            if !narrow(folder.path, to: 0o700) {
                Log.error("paths: could not make a health folder owner-only", ["folder": sub])
            }
        }
        Log.attempt("paths: could not mark the data folder swept") {
            try PrivateFile.write(Data(Build.id.utf8), to: sweptMarker, atomically: true)
        }
    }

    private static func narrow(_ path: String, to mode: mode_t) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_mode & 0o777 == mode || chmod(path, mode) == 0
    }

    public static func isBehavioral(_ name: String) -> Bool {
        if name == "clipboard" {
            return true
        }
        for prefix in ["events", "observations", "lodestar.log", "state.json", "state.sealed", "rollups.json",
                       "draft-in-flight", "feedback-outbox", "logbook-unreadable", "state-unreadable",
                       "releases"]
            where name == prefix || name.hasPrefix(prefix + ".") || name.hasPrefix(prefix + "-")
        {
            return true
        }
        return false
    }

    public static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        Log.attemptUnlessAbsent("paths: could not exclude a file from backup") { try url.setResourceValues(values) }
    }

    public static func restrict(_ file: URL) {
        Log.attemptUnlessAbsent("paths: could not make a file owner-only") {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    public static func migrateIfNeeded() {
        prepare()
        let fm = FileManager.default
        for name in ["state.json", "state.json.bak", "lodestar.log",
                     "lodestar.log.1", "lodestar.log.2"]
        {
            let old = config.appendingPathComponent(name)
            let new = data.appendingPathComponent(name)
            guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { continue }
            if name.hasPrefix("state.json"), fm.fileExists(atPath: data.appendingPathComponent(stateSealedName).path) {
                continue
            }
            do {
                try fm.moveItem(at: old, to: new)
            } catch {
                Log.attempt("paths: could not copy \(name) either") { try fm.copyItem(at: old, to: new) }
                Log.error("paths: could not move \(name) (\(error)) — copied instead, old file left in place")
            }
        }
    }
}
