import Foundation
import ObjectiveC
import Synchronization

enum ContactsSeal {
    private static let refused = Atomic<Int>(0)
    private static let installedImp = Mutex<IMP?>(nil)

    static var refusals: Int {
        refused.load(ordering: .relaxed)
    }

    static var imp: IMP? {
        installedImp.withLock { $0 }
    }

    static var currentImp: IMP? {
        guard let cls = objc_lookUpClass("CNContactStore"),
              let method = class_getClassMethod(cls, NSSelectorFromString("initialize")) else { return nil }
        return method_getImplementation(method)
    }

    static func install() {
        guard installedImp.withLock({ $0 }) == nil,
              objc_lookUpClass("CNContactStore") != nil,
              let meta = objc_getMetaClass("CNContactStore") as? AnyClass else { return }
        let block: @convention(block) (AnyObject) -> Void = { _ in refused.add(1, ordering: .relaxed) }
        let imp = imp_implementationWithBlock(block)
        class_replaceMethod(meta, NSSelectorFromString("initialize"), imp, "v@:")
        installedImp.withLock { $0 = imp }
    }
}

@section("__DATA,__mod_init_func")
@used
private let installContactsSeal: @convention(c) () -> Void = { ContactsSeal.install() }
