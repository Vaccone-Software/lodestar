import Foundation
import Stoic
import StoicTime

public enum Quarantine {
    @discardableResult
    public static func setAside(_ file: URL, keepOriginal: Bool = false) -> URL {
        let stamp = ISO8601DateFormatter().string(from: Moment.now.date)
            .replacingOccurrences(of: ":", with: "-")
        let quarantine = file.appendingPathExtension("corrupt-\(stamp)")
        if keepOriginal {
            Log.attempt("stores: could not copy an unreadable file aside", ["file": file.lastPathComponent]) {
                try FileManager.default.copyItem(at: file, to: quarantine)
            }
        } else {
            Log.attempt("stores: could not move an unreadable file aside", ["file": file.lastPathComponent]) {
                try FileManager.default.moveItem(at: file, to: quarantine)
            }
        }
        return quarantine
    }
}
