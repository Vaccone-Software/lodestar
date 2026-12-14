import Foundation
import LodestarConfig
import LodestarCore
import LodestarRecords
import Synchronization

final class PersonKeeper {
    private(set) var person: Person?
    private let file: PersonFile
    private let ring: Vault.Ring
    private let queue: DispatchQueue
    private let generation = PersonGeneration()
    private var moving = false
    private var moveFailed = false

    var changed: () -> Void = {}
    var flash: (String) -> Void = { _ in }
    var stripConfig: () -> String? = { nil }

    init(directory: URL = Paths.data, ring: Vault.Ring,
         queue: DispatchQueue = DispatchQueue(label: "lodestar.person", qos: .utility))
    {
        file = PersonFile(directory: directory, ring: ring)
        self.ring = ring
        self.queue = queue
    }

    func read(_ read: PersonFile.Read) {
        switch read {
        case let .person(read):
            person = read
        case let .unavailable(why):
            person = nil
            Log.error("health: person.json could not be read (\(why)); the facts about you wait for the next launch")
        }
        changed()
    }

    func set(_ path: String, to value: ConfigValue, healthOn: Bool) -> String? {
        guard healthOn else { return "Needs health" }
        guard let current = person else { return "the health record has not opened yet" }
        let text: String
        switch value {
        case let .string(string): text = string
        case let .int(number): text = String(number)
        default: return "\(path) takes a word or a year"
        }
        let next: Person
        do { next = try current.setting(path, to: text) } catch { return "\(error)" }
        guard next != current else { return nil }
        person = next
        changed()
        save(next, over: current, announce: true) { _ in }
        return nil
    }

    func moveOutOfConfig(born: Int?, hand: String) {
        guard !moving, !moveFailed, let current = person, born != nil || !hand.isEmpty else { return }
        switch ring.availability {
        case .paused, .keyLost: return
        default: break
        }
        let merged = current.movingIn(born: born, hand: hand)
        moving = true
        person = merged
        let strip = { [weak self] in
            guard let self else { return }
            if let problem = stripConfig() {
                Log.error("health: the facts about you are sealed but the config still holds them", ["problem": problem])
            }
            moving = false
        }
        guard merged != current else { return strip() }
        changed()
        save(merged, over: current, announce: false) { [weak self] saved in
            if saved {
                strip()
            } else {
                self?.moving = false
                self?.moveFailed = true
            }
        }
    }

    func forget() {
        generation.bump()
        person = Person()
        moving = false
        changed()
    }

    func drainForTesting() {
        queue.sync {}
    }

    private func save(_ next: Person, over previous: Person, announce: Bool, done: @escaping (Bool) -> Void) {
        let file = file
        let mine = generation.value
        let counter = generation
        queue.async { [weak self] in
            guard counter.value == mine else { return }
            let written = file.write(next)
            if counter.value != mine {
                Log.attemptUnlessAbsent("health: could not remove a person.json that was superseded while it was written") {
                    try FileManager.default.removeItem(at: file.stored.url)
                }
            }
            DispatchQueue.main.async {
                guard let self, counter.value == mine else { return }
                guard written != .written else { return done(true) }
                Log.error("health: person.json was not written", ["why": "\(written)"])
                if self.person == next {
                    self.person = previous
                }
                if announce {
                    self.flash("✕ Not saved. The health record could not be written")
                }
                self.changed()
                done(false)
            }
        }
    }
}

final class PersonGeneration: Sendable {
    private let current = Mutex(0)
    var value: Int {
        current.withLock { $0 }
    }

    func bump() {
        current.withLock { $0 += 1 }
    }
}
