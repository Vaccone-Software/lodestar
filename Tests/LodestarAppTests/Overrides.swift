import AppKit
@testable import LodestarWindows
import XCTest

func withOverride<Owner, Value, Result>(_ keyPath: ReferenceWritableKeyPath<Owner.Type, Value>, to value: Value,
                                        _ body: () throws -> Result) rethrows -> Result
{
    let owner = Owner.self
    let prior = owner[keyPath: keyPath]
    owner[keyPath: keyPath] = value
    defer { owner[keyPath: keyPath] = prior }
    return try body()
}

func withPresentationFrame<Result>(_ frame: NSRect, _ body: () throws -> Result) rethrows -> Result {
    try withOverride(\ActivePolicy.Type.frameOverride, to: frame, body)
}

extension XCTestCase {
    func setOverride<Owner, Value>(_ keyPath: ReferenceWritableKeyPath<Owner.Type, Value>, to value: Value) {
        let owner = Owner.self
        let prior = owner[keyPath: keyPath]
        owner[keyPath: keyPath] = value
        addTeardownBlock { owner[keyPath: keyPath] = prior }
    }
}
