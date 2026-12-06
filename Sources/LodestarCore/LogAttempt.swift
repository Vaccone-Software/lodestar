import Foundation
import StoicStore

public extension Log {
    @discardableResult
    static func attempt<T>(
        _ doing: String, _ fields: KeyValuePairs<String, Any> = [:], _ body: () throws -> T,
    ) -> T? {
        do {
            return try body()
        } catch is CancellationError {
            return nil
        } catch {
            failed(doing, fields, error)
            return nil
        }
    }

    @discardableResult
    static func attempt<T>(
        _ doing: String, _ fields: KeyValuePairs<String, Any> = [:],
        _ body: nonisolated(nonsending) () async throws -> T,
    ) async -> T? {
        do {
            return try await body()
        } catch is CancellationError {
            return nil
        } catch {
            failed(doing, fields, error)
            return nil
        }
    }

    static func attemptUnlessAbsent(
        _ doing: String, _ fields: KeyValuePairs<String, Any> = [:], _ body: () throws -> Void,
    ) {
        do {
            try body()
        } catch where isAbsence(error) {
            return
        } catch {
            failed(doing, fields, error)
        }
    }

    internal static func isAbsence(_ error: any Error) -> Bool {
        if let store = error as? StoreError {
            return store.kind == .notFound
        }
        if let cocoa = error as? CocoaError {
            return cocoa.code == .fileNoSuchFile || cocoa.code == .fileReadNoSuchFile
        }
        if let posix = error as? POSIXError {
            return posix.code == .ENOENT
        }
        return false
    }

    private static func failed(_ doing: String, _ fields: KeyValuePairs<String, Any>, _ error: any Error) {
        warning(doing, fields: Array(fields) + [(key: "error", value: "\(error)")])
    }
}
