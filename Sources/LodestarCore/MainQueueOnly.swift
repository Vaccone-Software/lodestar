import Foundation

// stoic:allow(unchecked-sendable): an immutable `let` box whose value every use site calls (or reads through) only on the main queue, inside `DispatchQueue.main.async` or a `queue` that is main in the app, so the value is never used on two threads at once
struct MainQueueOnly<T>: @unchecked Sendable {
    let value: T
}

struct WeakRef<T: AnyObject> {
    weak var object: T?
    init(_ object: T) {
        self.object = object
    }
}
