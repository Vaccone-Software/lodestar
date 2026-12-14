import Foundation
import LodestarCore
import LodestarLanguage
import LodestarText
import Synchronization

enum DictationLexicon {
    static var given: Pronouncer? {
        get { givenPronouncer.withLock { $0 } }
        set { givenPronouncer.withLock { $0 = newValue } }
    }

    private static let givenPronouncer = Mutex<Pronouncer?>(nil)
    static var pronouncer: Pronouncer {
        given ?? bundled
    }

    private static let bundled: Pronouncer = {
        CommonWords.frequentListURL = Bundle.main.url(forResource: "common-words", withExtension: "txt")
        guard let url = Bundle.main.url(forResource: "cmudict", withExtension: "dict"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            Log.info("draft", ["pronunciations": "missing, spelling rules only"])
            return Pronouncer()
        }
        let pronouncer = Pronouncer(cmu: text)
        CommonWords.warm()
        Log.info("draft", ["pronunciations": pronouncer.wordCount])
        return pronouncer
    }()
}
