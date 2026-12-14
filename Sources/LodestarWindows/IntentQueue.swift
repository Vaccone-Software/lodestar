import CoreGraphics
import Foundation
import Stoic
import StoicTime

public struct IntentQueue {
    public struct Intent {
        let matches: (WindowModel.Window) -> Bool
        let action: (WindowModel.Window) -> Void
        let expires: Date

        public init(matches: @escaping (WindowModel.Window) -> Bool,
                    action: @escaping (WindowModel.Window) -> Void,
                    expires: Date)
        {
            self.matches = matches
            self.action = action
            self.expires = expires
        }
    }

    private var intents: [Intent] = []

    public init() {}

    public mutating func expect(_ intent: Intent) {
        intents.append(intent)
    }

    public mutating func claim(_ window: WindowModel.Window,
                               now: Date = Moment.now.date) -> ((WindowModel.Window) -> Void)?
    {
        intents.removeAll { $0.expires < now }
        guard let index = intents.firstIndex(where: { $0.matches(window) }) else { return nil }
        return intents.remove(at: index).action
    }
}
