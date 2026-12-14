import AppKit
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarText
@testable import LodestarWindows
import ObjectiveC
import XCTest

struct Watched {
    let name: String
    let take: () -> Taken

    struct Taken {
        let moved: () -> (before: String, after: String)?
        let restore: () -> Void
    }

    static func describe(_ value: some Any) -> String {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return String(describing: value) }
        return mirror.children.first.map { describe($0.value) } ?? "nil"
    }

    init<Value>(_ name: String, read: @escaping () -> Value, write: @escaping (Value) -> Void,
                same: @escaping (Value, Value) -> Bool, shown: @escaping (Value) -> String = Watched.describe)
    {
        self.name = name
        take = {
            let before = read()
            return Taken(moved: { let after = read(); return same(before, after) ? nil : (shown(before), shown(after)) },
                         restore: { write(before) })
        }
    }

    static func value<Owner>(_ name: String, _ keyPath: ReferenceWritableKeyPath<Owner.Type, some Equatable>) -> Watched {
        let owner = Owner.self
        return Watched(name, read: { owner[keyPath: keyPath] }, write: { owner[keyPath: keyPath] = $0 }, same: ==)
    }

    static func closure<Owner, Function>(_ name: String, _ keyPath: ReferenceWritableKeyPath<Owner.Type, Function>,
                                         answer: @escaping (Function) -> String) -> Watched
    {
        let owner = Owner.self
        return Watched(name, read: { owner[keyPath: keyPath] }, write: { owner[keyPath: keyPath] = $0 },
                       same: { answer($0) == answer($1) }, shown: answer)
    }

    static func object<Owner>(_ name: String, _ keyPath: ReferenceWritableKeyPath<Owner.Type, (some AnyObject)?>) -> Watched {
        let owner = Owner.self
        return Watched(name, read: { owner[keyPath: keyPath] }, write: { owner[keyPath: keyPath] = $0 },
                       same: { $0 === $1 }, shown: { $0.map { "\(type(of: $0))" } ?? "none" })
    }
}

enum LeakGuard {
    static let core: [Watched] = [
        .value("ActivePolicy.frameOverride", \ActivePolicy.Type.frameOverride),
        .value("Log.stdoutEnabled", \Log.Type.stdoutEnabled),
        .value("Log.fileEnabled", \Log.Type.fileEnabled),
        .closure("Log.listener", \Log.Type.listener) { $0 == nil ? "none" : "a listener" },
        .value("ControlSocket.probeWait", \ControlSocket.Type.probeWait),
        .value("CommonWords.frequentListURL", \CommonWords.Type.frequentListURL),
    ]

    static func leaks(during body: () throws -> Void) rethrows -> [String] {
        let taken = LeakRegistry.watched.map { ($0.name, $0.take()) }
        try body()
        return taken.compactMap { name, taken in
            guard let (before, after) = taken.moved() else { return nil }
            taken.restore()
            return "\(name) was \(before) when this test began and is \(after) after it. Set it with setOverride or "
                + "withOverride, which put it back, or put it back in tearDown."
        }
    }

    private(set) nonisolated(unsafe) static var installed = false

    fileprivate static func install() {
        setlinebuf(stdout)
        LeakRegistry.installFixtures()
        LeakRegistry.pinEnvironment()
        OffScreenGuard.watch()
        guard !installed, let method = class_getInstanceMethod(XCTestCase.self, #selector(XCTestCase.invokeTest)) else { return }
        installed = true
        typealias Invoke = @convention(c) (XCTestCase, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Invoke.self)
        let block: @convention(block) (XCTestCase) -> Void = { test in
            OffScreenGuard.begin()
            let leaks = leaks { original(test, #selector(XCTestCase.invokeTest)) }
            for leak in leaks + OffScreenGuard.violations() {
                test.record(XCTIssue(type: .assertionFailure, compactDescription: leak,
                                     sourceCodeContext: XCTSourceCodeContext(location: XCTSourceCodeLocation(
                                         filePath: #filePath, lineNumber: #line,
                                     ))))
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

@section("__DATA,__mod_init_func")
@used
private let installLeakGuard: @convention(c) () -> Void = { LeakGuard.install() }
