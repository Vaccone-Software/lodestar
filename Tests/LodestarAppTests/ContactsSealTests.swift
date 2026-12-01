import Foundation
import ObjectiveC
import XCTest

final class ContactsSealTests: XCTestCase {
    func testTheContactsFrameworkIsInTheProcessAndItsStartIsOurs() throws {
        let cls = try XCTUnwrap(objc_lookUpClass("CNContactStore"),
                                "the app links Contacts through AuthenticationServices; if it no longer does, this seal can go")
        let imp = try XCTUnwrap(ContactsSeal.currentImp)
        XCTAssertEqual(imp, ContactsSeal.imp, "CNContactStore's +initialize is not the seal's, so the first message to the class opens the real address book")
        XCTAssertNotNil(class_getClassMethod(cls, NSSelectorFromString("initialize")))
    }

    func testAskingTheClassToInitializeDoesNothingButCount() throws {
        let cls = try XCTUnwrap(objc_lookUpClass("CNContactStore"))
        guard ContactsSeal.currentImp == ContactsSeal.imp else { return XCTFail("the seal is not in place") }
        _ = (cls as AnyObject).description
        let before = ContactsSeal.refusals
        _ = (cls as AnyObject).perform(NSSelectorFromString("initialize"))
        XCTAssertEqual(ContactsSeal.refusals, before + 1)
    }
}
