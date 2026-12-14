import Foundation
import LodestarCore

package enum DraftRecovery {
    package static func restore(_ stranded: String,
                                keepCard: (String) -> Bool,
                                pasteboard: (String) -> Void,
                                flash: (String) -> Void)
    {
        if keepCard(stranded) {
            flash("⌂ Your draft is in the clipboard history")
        } else {
            pasteboard(stranded)
            flash("⌂ Your draft is on the clipboard")
        }
        Log.info("draft", ["recovered": stranded.count])
    }
}
