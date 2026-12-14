import Darwin
import Foundation
import LodestarCore
import SQLite3

public enum FirefoxProfiles {
    public struct INIEntry: Equatable, Sendable {
        public var name: String?
        public var path: String?
        public var isRelative = true
        public var storeID: String?
    }

    public static func root(home: URL, for browser: Browser = .firefox) -> URL {
        home.appendingPathComponent("Library/Application Support/\(browser.geckoRoot ?? "Firefox")", isDirectory: true)
    }

    public static func parse(profilesINI text: String) -> [INIEntry] {
        var entries: [INIEntry] = []
        var current: INIEntry?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                if let current {
                    entries.append(current)
                }
                current = line.lowercased().hasPrefix("[profile") ? INIEntry() : nil
                continue
            }
            guard current != nil, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].lowercased()
            let value = String(line[line.index(after: equals)...])
            switch key {
            case "name": current?.name = value
            case "path": current?.path = value
            case "isrelative": current?.isRelative = value != "0"
            case "storeid": current?.storeID = value.isEmpty ? nil : value
            default: break
            }
        }
        if let current {
            entries.append(current)
        }
        return entries
    }

    public static func absolute(_ path: String, isRelative: Bool, root: URL) -> String {
        let resolved = isRelative ? root.appendingPathComponent(path).path : path
        return (resolved as NSString).standardizingPath
    }

    public static func groupRows(database path: String) throws -> [(name: String, path: String)] {
        do {
            return try rows(opening: path, flags: SQLITE_OPEN_READONLY)
        } catch let first as GroupError {
            guard !FileManager.default.fileExists(atPath: path + "-shm"),
                  let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { throw first }
            return try rows(opening: "file:\(encoded)?immutable=1", flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
        }
    }

    private static func rows(opening path: String, flags: Int32) throws -> [(name: String, path: String)] {
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(path, &db, flags, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            throw GroupError(code: opened, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "open")
        }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "SELECT name, path FROM Profiles ORDER BY id", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else {
            throw GroupError(code: prepared, message: String(cString: sqlite3_errmsg(db)))
        }
        var rows: [(String, String)] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE {
                break
            }
            guard step == SQLITE_ROW else {
                throw GroupError(code: step, message: String(cString: sqlite3_errmsg(db)))
            }
            guard let name = sqlite3_column_text(statement, 0), let folder = sqlite3_column_text(statement, 1) else {
                continue
            }
            rows.append((String(cString: name), String(cString: folder)))
        }
        return rows
    }

    public struct GroupError: Error, CustomStringConvertible {
        public let code: Int32
        public let message: String
        public var description: String {
            "sqlite \(code): \(message)"
        }
    }

    public static func listing(root: URL) -> ProfileListing {
        let text: String
        do {
            text = try String(contentsOf: root.appendingPathComponent("profiles.ini"), encoding: .utf8)
        } catch {
            return ProfileListing.failure(error)
        }
        let entries = parse(profilesINI: text)
        var seen = Set<String>()
        var listed: [ListedProfile] = []
        func add(_ name: String, _ directory: String) {
            guard seen.insert(directory).inserted else { return }
            listed.append(ListedProfile(name: name, locator: directory))
        }
        let stores = entries.compactMap(\.storeID).reduce(into: [String]()) {
            if !$0.contains($1) {
                $0.append($1)
            }
        }
        if stores.isEmpty {
            for entry in entries {
                guard let name = entry.name, let path = entry.path else { continue }
                add(name, absolute(path, isRelative: entry.isRelative, root: root))
            }
            return .profiles(listed)
        }
        for store in stores {
            let database = root.appendingPathComponent("Profile Groups/\(store).sqlite").path
            let access = open(database, O_RDONLY)
            guard access >= 0 else { return ProfileListing.failure(errno: errno) }
            close(access)
            do {
                for row in try groupRows(database: database) {
                    add(row.name, absolute(row.path, isRelative: !row.path.hasPrefix("/"), root: root))
                }
            } catch {
                return .unreadable("\(store).sqlite: \(error)")
            }
        }
        return .profiles(listed)
    }

    public static func profileDirectory(lockPaths: [String], known: Set<String>) -> String? {
        for path in lockPaths where path.hasSuffix("/.parentlock") {
            let directory = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
            if known.contains(directory) {
                return directory
            }
            let resolved = (directory as NSString).resolvingSymlinksInPath
            if let match = known.first(where: { ($0 as NSString).resolvingSymlinksInPath == resolved }) {
                return match
            }
        }
        return nil
    }

    public static func lockPaths(pid: pid_t) -> [String] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride)
        let filled = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return [] }
        var paths: [String] = []
        for descriptor in descriptors.prefix(Int(filled) / stride)
            where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE)
        {
            var info = vnode_fdinfowithpath()
            let read = proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO,
                                      &info, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
            guard read > 0 else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if path.hasSuffix("/.parentlock") {
                paths.append(path)
            }
        }
        return paths
    }
}
