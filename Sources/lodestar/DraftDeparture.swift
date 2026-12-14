import Foundation
import LodestarLanguage
import LodestarText

extension Draft.Buffer {
    mutating func applyBefore(_ change: Draft.Settler.Landing.Before, at point: Int) -> Int {
        guard change != .unchanged else { return 0 }
        var end = point
        while end > 0, characters[end - 1].isWhitespace {
            end -= 1
        }
        guard end > 0 else { return 0 }
        switch change {
        case .dropPeriod:
            guard characters[end - 1] == "." else { return 0 }
            replace((end - 1) ..< end, with: "")
            return -1
        case let .add(mark):
            replace(end ..< end, with: String(mark))
            return 1
        case .unchanged:
            return 0
        }
    }
}

final class Departure {
    private(set) var buffer: Draft.Buffer
    private var settler: Draft.Settler
    private var reservation: Draft.Reservation
    private let session: Int

    init(buffer: Draft.Buffer, settler: Draft.Settler, reservation: Draft.Reservation, session: Int) {
        self.buffer = buffer
        self.settler = settler
        self.reservation = reservation
        self.session = session
    }

    var text: String {
        buffer.text + (buffer.ghost.isEmpty ? "" : Draft.separator(after: buffer.characters, before: buffer.ghost) + buffer.ghost)
    }

    func take(_ heard: Heard) {
        buffer.clearGhost()
        let standing = reservation
        reservation = reservation.after(.landed(session: session))
        if let standing = standing.reserved(for: session) {
            if buffer.slice(standing.range) == standing.text {
                let landing = settler.land(heard, after: buffer.slice(max(0, standing.range.lowerBound - 200) ..< standing.range.lowerBound),
                                           canReachBack: false)
                let shift = buffer.applyBefore(landing.before, at: standing.range.lowerBound)
                let range = (standing.range.lowerBound + shift) ..< (standing.range.upperBound + shift)
                let lead = Draft.separator(after: buffer.characters[..<range.lowerBound], before: landing.text)
                buffer.replace(range, with: lead + landing.text)
            } else if let rest = Draft.Reserved.remainder(of: heard, after: standing.text) {
                land(rest, at: Draft.Reserved.end(of: standing.range, was: standing.base, now: buffer.characters))
            }
            return
        }
        var at = buffer.cursor
        if case let .anchor(place, _, mine) = standing, mine == session {
            at = place
        }
        land(heard, at: min(at, buffer.count))
    }

    private func land(_ heard: Heard, at point: Int) {
        let landing = settler.land(heard, after: buffer.slice(max(0, point - 200) ..< point), canReachBack: false)
        let at = point + buffer.applyBefore(landing.before, at: point)
        let lead = Draft.separator(after: buffer.characters[..<at], before: landing.text)
        let replacement = lead + landing.text
        buffer.replace(at ..< at, with: replacement)
        buffer.setCursor(at + replacement.count)
    }
}
