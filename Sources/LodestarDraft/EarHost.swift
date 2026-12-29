import Foundation
import LodestarCore
import LodestarEars
import LodestarEditor
import LodestarLanguage
import Stoic

package final class EarHost {
    static let folder = Paths.data.appendingPathComponent("ears", isDirectory: true)
    static let idle: Duration = .seconds(1800)
    static let modelIdle: Duration = .seconds(300)

    package private(set) var ear: SettlingEar?
    package private(set) var backgroundEar: SettlingEar?
    package private(set) var live: LiveEar?
    private var liveWarm = false
    private(set) var tier: EarTier = .apple
    private var pressure: DispatchSourceMemoryPressure?
    private let clock: AnyClock
    private lazy var residency = StateMachine(EarResidency.self, initial: .init(), clock: clock) { [weak self] effect in
        self?.perform(effect)
    }

    private lazy var earSpan: Span = .init(IdleSpan.self, initial: .kept, label: "lodestar.ears.idle", clock: clock) { [weak self] _ in
        Task { @MainActor [weak self] in
            guard let self, earSpan.state == .over else { return }
            unloadEars()
        }
    }

    private lazy var modelSpan: Span = .init(IdleSpan.self, initial: .kept, label: "lodestar.draft-model.idle", clock: clock) { [weak self] _ in
        Task { @MainActor [weak self] in
            guard let self, modelSpan.state == .over else { return }
            releaseModel()
        }
    }

    private typealias Span = StateMachine<IdleSpan.State, IdleSpan.Event>
    private var phraseLoad: Task<Void, Error>?
    private let modelLane = ResidencyLane()
    private let liveLane = ResidencyLane()

    package let download = EditorDownload(root: EarHost.folder)
    package var ready: (EarTier) -> Void = { _ in }
    private var named = ""
    private var suited: EarTier = .apple

    package let cleanupDownload: EditorDownload
    package var editorFetching: () -> EditorManifest? = { nil }
    package var sharesEditor: (CleanupModel) -> Bool = { _ in false }
    package var prepareShared: () -> Void = {}
    package var cleanupChanged: () -> Void = {}
    package var cleanupSettled: () -> Void = {}
    package var fetchingCleanup: EditorManifest? {
        guard case let .cleanup(model)? = cleanupDownload.model else { return nil }
        if case .failed = cleanupDownload.state {
            return nil
        }
        return model.manifest
    }

    package private(set) var draftModel: DraftModel?
    package var loaded: () -> Void = {}
    var hasCleanup: (CleanupModel) -> Bool = { EditorModels.directory(for: $0.manifest) != nil }

    package var wantedCleanup: CleanupModel? {
        suited.cleanup
    }

    package var cleanup: CleanupModel? {
        guard let model = tier.cleanup, hasCleanup(model) else { return nil }
        return model
    }

    private func fetchIfMissing() {
        guard suited != .apple, !named.isEmpty || mayFetch() else { return }
        if let missing = ([suited.liveEngine].compactMap(\.self) + suited.engines).first(where: { !Self.hasEngine($0) }) {
            if download.model != .ear(missing) {
                download.fetch(.ear(missing))
            }
            return
        }
        guard let model = suited.cleanup, EditorModels.directory(for: model.manifest) == nil,
              editorFetching()?.folder != model.manifest.folder else { return }
        cleanupDownload.fetch(.cleanup(model))
    }

    package init(clock: AnyClock? = nil, cleanupDownload: EditorDownload = EditorDownload(root: EditorModels.root)) {
        self.clock = clock ?? Ambient.current.clock
        self.cleanupDownload = cleanupDownload
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let event = pressure?.data else { return }
            if event.contains(.critical) {
                self?.memoryPressure()
            } else {
                self?.memoryWarning()
            }
        }
        pressure.resume()
        self.pressure = pressure
        download.finishedEar = { [weak self] engine in
            guard let self else { return }
            Log.info("draft", ["ear downloaded": engine])
            configure(named)
            guard engine != EarEngines.nemotron else {
                fetchIfMissing()
                return
            }
            arrived()
            ready(tier)
            fetchIfMissing()
        }
        cleanupDownload.finishedCleanup = { [weak self] model in
            guard let self else { return }
            Log.info("draft", ["intent model downloaded": model.rawValue])
            configure(named)
            cleanupChanged()
            cleanupSettled()
        }
        cleanupDownload.changed = { [weak self] in
            guard let self, case .failed = self.cleanupDownload.state else { return }
            cleanupSettled()
        }
    }

    static func modelFolder(_ engine: String) -> URL {
        if let manifest = EarEngines.manifest(engine) {
            return folder.appendingPathComponent(EditorManifest(manifest).folder, isDirectory: true)
        }
        return folder.appendingPathComponent(engine, isDirectory: true)
    }

    static func hasEngine(_ engine: String) -> Bool {
        let url = modelFolder(engine)
        if let manifest = EarEngines.manifest(engine) {
            return EditorModels.isComplete(url, EditorManifest(manifest))
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return !files.isEmpty
    }

    static func hasModel(_ tier: EarTier) -> Bool {
        tier.engines.allSatisfy(hasEngine)
    }

    package var mayFetch: () -> Bool = { true }

    private var missing: [EditorManifest] {
        Self.missing(for: suited)
    }

    private static func missing(for tier: EarTier) -> [EditorManifest] {
        guard tier != .apple else { return [] }
        let ears = ([tier.liveEngine].compactMap(\.self) + tier.engines)
            .filter { !hasEngine($0) }
            .compactMap { EarEngines.manifest($0).map(EditorManifest.init) }
        let model = tier.cleanup.flatMap { EditorModels.directory(for: $0.manifest) == nil ? $0.manifest : nil }
        return ears + [model].compactMap(\.self)
    }

    package var needsDownload: Bool {
        !missing.isEmpty
    }

    package var hasSomeModel: Bool {
        guard suited != .apple else { return false }
        return ([suited.liveEngine].compactMap(\.self) + suited.engines).contains(where: Self.hasEngine)
    }

    package var downloadSize: String {
        Self.size(of: missing)
    }

    package var offeredSize: String? {
        guard named == EarTier.apple.rawValue else { return nil }
        let best = EarTier.resolved("", memoryGB: EditorEngine.physicalGB, hasModel: { _ in true })
        return best == .apple ? nil : Self.size(of: Self.missing(for: best))
    }

    private static func size(of manifests: [EditorManifest]) -> String {
        String(format: "%.1f GB", manifests.reduce(0.0) { $0 + Double($1.total) } / 1e9)
    }

    package func fetchNow() {
        fetchIfMissing()
    }

    package func configure(_ named: String) {
        self.named = named
        suited = EarTier.resolved(named, memoryGB: EditorEngine.physicalGB, hasModel: { _ in true })
        if !named.isEmpty {
            fetchIfMissing()
        }
        if case let .ear(engine)? = download.model, !suited.engines.contains(engine) {
            download.cancel(keepingPartial: true)
        }
        if let fetching = cleanupDownload.model, fetching != suited.cleanup.map(ModelID.cleanup) {
            cleanupDownload.cancel(keepingPartial: true)
        }
        defer { adoptCleanup(); adoptLive() }
        let next = EarTier.resolved(named, memoryGB: EditorEngine.physicalGB, hasModel: Self.hasModel)
        guard next != tier || (ear == nil && next != .apple) else { return }
        func make(_ engine: String?, keeping old: SettlingEar?) -> SettlingEar? {
            guard let engine else { old?.unload(); return nil }
            if let old, old.name == engine {
                return old
            }
            old?.unload()
            return EarFactory.make(engine, folder: Self.modelFolder(engine), qwen: { ServiceEar(name: $0, folder: $1) })
        }
        ear = make(next.engine, keeping: ear)
        backgroundEar = make(next.backgroundEngine, keeping: backgroundEar)
        tier = next
        Log.info("draft", ["ear": next.rawValue, "engine": next.engine ?? "none",
                           "behind": next.backgroundEngine ?? "none", "ready": ear != nil])
        if next == suited, next == .apple || Self.hasModel(next) {
            Self.removeAll(except: next)
            cleanupChanged()
        }
    }

    private func adoptCleanup() {
        let wanted = cleanup.flatMap { sharesEditor($0) ? nil : $0 }
        guard wanted != draftModel?.model else { return }
        if let old = draftModel {
            modelLane.run { await old.release() }
        }
        draftModel = wanted.map { DraftModel(model: $0) }
    }

    private func adoptLive() {
        guard let engine = suited.liveEngine, Self.hasEngine(engine) else {
            if let old = live {
                liveLane.run { await old.unload() }
            }
            live = nil
            liveWarm = false
            return
        }
        if live == nil {
            live = LiveEar(folder: Self.modelFolder(engine))
        }
        prepareLive()
    }

    private func prepareLive() {
        guard let live, !liveWarm else { return }
        liveWarm = true
        liveLane.run(priority: .utility) { [weak self] in
            await live.prepare()
            let warm = await live.isWarm
            await MainActor.run {
                [weak self] in if !warm {
                    self?.liveWarm = false
                }
            }
        }
    }

    package func editorChanged() {
        adoptCleanup()
    }

    @discardableResult
    static func removeAll(except keep: EarTier, root: URL = folder) -> [String] {
        var removed: [String] = []
        let kept = Set(([keep.liveEngine].compactMap(\.self) + keep.engines)
            .compactMap(EarEngines.manifest).map { EditorManifest($0).folder })
        let known = EarEngines.all + [ParakeetEar.Variant.v3.name]
        for engine in known {
            guard let manifest = EarEngines.manifest(engine).map(EditorManifest.init), !kept.contains(manifest.folder) else { continue }
            let model = root.appendingPathComponent(manifest.folder, isDirectory: true)
            let partial = root.appendingPathComponent(".\(manifest.folder).partial", isDirectory: true)
            for url in [model, partial] where FileManager.default.fileExists(atPath: url.path) {
                Log.attemptUnlessAbsent("draft: could not remove an ear's files", ["name": url.lastPathComponent]) {
                    try FileManager.default.removeItem(at: url)
                }
                if url == model {
                    removed.append(engine)
                }
                Log.info("draft", ["ear removed": url.lastPathComponent])
            }
        }
        return removed
    }

    package func warm() {
        fetchIfMissing()
        residency.send(.opened)
    }

    func arrived() {
        residency.send(.arrived)
    }

    package func rest() {
        residency.send(.closed)
    }

    func memoryPressure() {
        Log.info("draft", ["memory pressure": true, "ear in use": residency.state.busy])
        draftModel?.memoryPressed()
        residency.send(.critical)
    }

    func memoryWarning() {
        Log.info("draft", ["memory warning": true, "in use": residency.state.busy])
        draftModel?.memoryPressed()
        residency.send(.warning)
    }

    package func hear(_ samples: [Float], context: [String],
                      done: @escaping (Result<(heard: Heard, ear: String), Error>) -> Void)
    {
        guard let chosen = backgroundEar ?? ear else { return done(.failure(Transcribe.Failure.noEar)) }
        let cold = !chosen.isLoaded
        let mine = cold && residency.state.loading == nil
        residency.send(.phraseBegan(cold: cold))
        let load = mine ? phraseLoad : nil
        let residency = residency
        Task(priority: .medium) { [weak self] in
            let result: Result<(heard: Heard, ear: String), Error>
            do {
                if let load {
                    try await load.value
                } else if cold {
                    for await state in residency.states() where state.loading == nil {
                        break
                    }
                }
                result = try await .success((chosen.transcribe(samples, context: context), chosen.name))
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                self?.residency.send(.phraseEnded)
                done(result)
            }
        }
    }

    private func perform(_ effect: EarResidency.Effect) {
        switch effect {
        case .load(.draft): loadEars()
        case .load(.phrase): loadPhraseEar()
        case .loadModel: loadModels()
        case .prepareLive: prepareLive()
        case .keepEars: earSpan.send(.keep)
        case .restEars: earSpan.send(.count(Self.idle))
        case .keepModel: modelSpan.send(.keep)
        case .restModel: modelSpan.send(.count(Self.modelIdle))
        case .unloadEars: unloadEars()
        case .unloadBehind: backgroundEar?.unload()
        case .unloadLive: unloadLive()
        case .releaseModel: releaseModel()
        }
    }

    private func loadEars() {
        let cold = [ear, backgroundEar].compactMap(\.self).filter { !$0.isLoaded }
        guard !cold.isEmpty else { return residency.send(.loadEnded(loaded: true)) }
        Task(priority: .medium) { [weak self] in
            for ear in cold {
                let began = ContinuousClock.now
                do {
                    try await ear.load()
                    Log.info("draft", ["ear": ear.name, "loaded ms": Int(began.secondsElapsed * 1000)])
                    await MainActor.run { [weak self] in self?.loaded() }
                } catch {
                    Log.info("draft", ["ear": ear.name, "load failed": "\(error)"])
                }
            }
            await MainActor.run { [weak self] in self?.residency.send(.loadEnded(loaded: true)) }
        }
    }

    private func loadPhraseEar() {
        guard let chosen = backgroundEar ?? ear else { return residency.send(.loadEnded(loaded: false)) }
        phraseLoad = Task(priority: .medium) { [weak self] in
            let began = ContinuousClock.now
            do {
                try await chosen.load()
                Log.info("draft", ["ear": chosen.name, "loaded ms": Int(began.secondsElapsed * 1000), "for": "transcribe"])
            } catch {
                await MainActor.run { [weak self] in self?.residency.send(.loadEnded(loaded: false)) }
                throw error
            }
            await MainActor.run { [weak self] in
                self?.loaded()
                self?.residency.send(.loadEnded(loaded: true))
            }
        }
    }

    private func loadModels() {
        guard let model = cleanup else { return }
        if let draftModel {
            modelLane.run(priority: .medium) { await draftModel.load() }
        } else if sharesEditor(model) {
            prepareShared()
        }
    }

    private func unloadEars() {
        ear?.unload()
        backgroundEar?.unload()
    }

    private func unloadLive() {
        guard let live else { return }
        liveWarm = false
        liveLane.run { await live.unload() }
    }

    private func releaseModel() {
        guard let model = draftModel else { return }
        modelLane.run { await model.release() }
    }

    #if DEBUG
        var earsLoading: Bool {
            residency.state.loading != nil
        }

        func settled() async {
            await modelLane.settled()
            await liveLane.settled()
        }

        func install(ear: SettlingEar?, behind: SettlingEar? = nil, tier: EarTier, model: DraftModel? = nil) {
            self.ear = ear
            backgroundEar = behind
            self.tier = tier
            draftModel = model
        }
    #endif
}
