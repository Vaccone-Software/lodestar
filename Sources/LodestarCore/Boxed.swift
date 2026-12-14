package struct Boxed<Value: Equatable & Sendable>: Equatable, Sendable {
    // stoic:allow(unchecked-sendable): copy on write: `update` writes a storage only after `isKnownUniquelyReferenced` says the writer holds the only reference, so a storage that two values or two threads can reach is never written
    @usableFromInline final class Storage: @unchecked Sendable {
        @usableFromInline var value: Value
        @usableFromInline init(_ value: Value) {
            self.value = value
        }
    }

    @usableFromInline var storage: Storage?

    @inlinable package init() {}

    @inlinable package var isEmpty: Bool {
        storage == nil
    }

    @inlinable package var value: Value? {
        get { storage?.value }
        set { storage = newValue.map(Storage.init) }
    }

    @inlinable package func read<Result>(_ body: (Value) -> Result) -> Result? {
        storage.map { body($0.value) }
    }

    @inlinable package mutating func update(creating make: @autoclosure () -> Value, _ body: (inout Value) -> Void) {
        if storage == nil {
            storage = Storage(make())
        } else if !isKnownUniquelyReferenced(&storage) {
            storage = Storage(storage!.value)
        }
        body(&storage!.value)
    }

    @inlinable package static func == (lhs: Boxed, rhs: Boxed) -> Bool {
        lhs.storage === rhs.storage || lhs.storage?.value == rhs.storage?.value
    }
}
