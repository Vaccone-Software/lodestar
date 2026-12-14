import Foundation

// stoic:allow(unchecked-sendable): an immutable `let` box whose value every use site calls (or reads through) only on the main queue, inside `DispatchQueue.main.async` or a `queue` that is main in the app, so the value is never used on two threads at once
package struct MainQueueOnly<T>: @unchecked Sendable {
    package let value: T

    package init(value: T) {
        self.value = value
    }
}

package struct WeakRef<T: AnyObject> {
    package weak var object: T?
    package init(_ object: T) {
        self.object = object
    }
}
