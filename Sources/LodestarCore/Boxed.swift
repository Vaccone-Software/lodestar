struct Boxed<Value: Equatable & Sendable>: Equatable, Sendable {
    // stoic:allow(unchecked-sendable): copy on write: `update` writes a storage only after `isKnownUniquelyReferenced` says the writer holds the only reference, so a storage that two values or two threads can reach is never written
    private final class Storage: @unchecked Sendable {
        var value: Value
        init(_ value: Value) {
            self.value = value
        }
    }

    private var storage: Storage?

    init() {}

    var isEmpty: Bool {
        storage == nil
    }

    var value: Value? {
        get { storage?.value }
        set { storage = newValue.map(Storage.init) }
    }

    func read<Result>(_ body: (Value) -> Result) -> Result? {
        storage.map { body($0.value) }
    }

    mutating func update(creating make: @autoclosure () -> Value, _ body: (inout Value) -> Void) {
        if storage == nil {
            storage = Storage(make())
        } else if !isKnownUniquelyReferenced(&storage) {
            storage = Storage(storage!.value)
        }
        body(&storage!.value)
    }

    static func == (lhs: Boxed, rhs: Boxed) -> Bool {
        lhs.storage === rhs.storage || lhs.storage?.value == rhs.storage?.value
    }
}
