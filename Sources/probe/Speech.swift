import AVFoundation
import Foundation
import LodestarCore
import Speech
import Stoic
import Synchronization

func runSpeech(_ args: inout [String]) {
    guard #available(macOS 26, *) else {
        print("probe speech: needs macOS 26 (SpeechAnalyzer)")
        exit(1)
    }
    var seconds = 20.0
    var words: [String] = []
    var dictation = false
    var cycle = false
    var requestSpeechAuth = false
    var file: String?
    var onMain = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--seconds": i += 1; seconds = Double(args[i]) ?? seconds
        case "--words": i += 1; words = args[i].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        case "--dictation": dictation = true
        case "--cycle": cycle = true
        case "--auth": requestSpeechAuth = true
        case "--file": i += 1; file = args[i]
        case "--main": onMain = true
        default: print("probe speech: unknown flag \(args[i])"); exit(2)
        }
        i += 1
    }
    let probe = SpeechProbe(seconds: seconds, words: words, dictation: dictation,
                            cycle: cycle, requestSpeechAuth: requestSpeechAuth, file: file)
    probe.onMain = onMain
    Task {
        do {
            try await probe.run()
        } catch {
            print("✕ \(error)")
            exit(1)
        }
        exit(0)
    }
    RunLoop.main.run()
}

@available(macOS 26, *)
final class SpeechProbe: Sendable {
    let seconds: Double
    let words: [String]
    let dictation: Bool
    let cycle: Bool
    let requestSpeechAuth: Bool
    let file: String?
    private struct Measured {
        var firstAudioAt: ContinuousClock.Instant?
        var firstResultAt: ContinuousClock.Instant?
        var restartAt: ContinuousClock.Instant?
        var firstResultAfterRestartAt: ContinuousClock.Instant?
        var volatileCount: Int = 0
        var finalCount: Int = 0
        var revisions: Int = 0
        var lastTextByStart: [Double: String] = [:]
        var settled: [(start: Double, text: String)] = []
        var settledChangedLater: Int = 0
        var engine: AVAudioEngine?
        var continuation: AsyncStream<AnalyzerInput>.Continuation?
        var converter: AVAudioConverter?
        var analyzerFormat: AVAudioFormat?
        var onMain: Bool = false
    }

    private let measured = Mutex(Measured())

    private let t0 = ContinuousClock.now
    private var firstAudioAt: ContinuousClock.Instant? {
        get { measured.withLock { $0.firstAudioAt } }
        set { measured.withLock { $0.firstAudioAt = newValue } }
    }

    private var firstResultAt: ContinuousClock.Instant? {
        get { measured.withLock { $0.firstResultAt } }
        set { measured.withLock { $0.firstResultAt = newValue } }
    }

    private var restartAt: ContinuousClock.Instant? {
        get { measured.withLock { $0.restartAt } }
        set { measured.withLock { $0.restartAt = newValue } }
    }

    private var firstResultAfterRestartAt: ContinuousClock.Instant? {
        get { measured.withLock { $0.firstResultAfterRestartAt } }
        set { measured.withLock { $0.firstResultAfterRestartAt = newValue } }
    }

    private var volatileCount: Int {
        get { measured.withLock { $0.volatileCount } }
        set { measured.withLock { $0.volatileCount = newValue } }
    }

    private var finalCount: Int {
        get { measured.withLock { $0.finalCount } }
        set { measured.withLock { $0.finalCount = newValue } }
    }

    private var revisions: Int {
        get { measured.withLock { $0.revisions } }
        set { measured.withLock { $0.revisions = newValue } }
    }

    private var lastTextByStart: [Double: String] {
        get { measured.withLock { $0.lastTextByStart } }
        set { measured.withLock { $0.lastTextByStart = newValue } }
    }

    private var settled: [(start: Double, text: String)] {
        get { measured.withLock { $0.settled } }
        set { measured.withLock { $0.settled = newValue } }
    }

    private var settledChangedLater: Int {
        get { measured.withLock { $0.settledChangedLater } }
        set { measured.withLock { $0.settledChangedLater = newValue } }
    }

    private var engine: AVAudioEngine? {
        get { measured.withLock { $0.engine } }
        set { measured.withLock { $0.engine = newValue } }
    }

    private var continuation: AsyncStream<AnalyzerInput>.Continuation? {
        get { measured.withLock { $0.continuation } }
        set { measured.withLock { $0.continuation = newValue } }
    }

    private var converter: AVAudioConverter? {
        get { measured.withLock { $0.converter } }
        set { measured.withLock { $0.converter = newValue } }
    }

    private var analyzerFormat: AVAudioFormat? {
        get { measured.withLock { $0.analyzerFormat } }
        set { measured.withLock { $0.analyzerFormat = newValue } }
    }

    var onMain: Bool {
        get { measured.withLock { $0.onMain } }
        set { measured.withLock { $0.onMain = newValue } }
    }

    init(seconds: Double, words: [String], dictation: Bool, cycle: Bool, requestSpeechAuth: Bool, file: String?) {
        self.seconds = seconds; self.words = words; self.dictation = dictation
        self.cycle = cycle; self.requestSpeechAuth = requestSpeechAuth; self.file = file
    }

    private func age() -> String {
        String(format: "%6.2fs", t0.secondsElapsed)
    }

    private func log(_ s: String) {
        print("\(age())  \(s)"); fflush(stdout)
    }

    func run() async throws {
        let locale = Locale.current
        log("locale \(locale.identifier)  module \(dictation ? "DictationTranscriber" : "SpeechTranscriber")  words \(words)")
        log("SFSpeechRecognizer auth status before: \(SFSpeechRecognizer.authorizationStatus().rawValue) (0 notDetermined 1 denied 2 restricted 3 authorized)")
        if requestSpeechAuth {
            let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
            log("requested speech auth → \(status.rawValue)")
        }

        let module: any SpeechModule
        if dictation {
            guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
                log("✕ DictationTranscriber: locale unsupported"); return
            }
            module = DictationTranscriber(
                locale: loc, contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: [.audioTimeRange],
            )
        } else {
            log("SpeechTranscriber.isAvailable \(SpeechTranscriber.isAvailable)")
            guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                log("✕ SpeechTranscriber: locale unsupported"); return
            }
            module = SpeechTranscriber(
                locale: loc, transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.audioTimeRange],
            )
        }
        let status = await AssetInventory.status(forModules: [module])
        log("asset status \(status)")
        if status != .installed, let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            log("downloading model assets…")
            let progress = request.progress
            let ticker = Task {
                while !Task.isCancelled {
                    do { try await Ambient.sleep(for: .seconds(2)) } catch { break }
                    self.log(String(format: "  %.0f%%", progress.fractionCompleted * 100))
                }
            }
            try await request.downloadAndInstall()
            ticker.cancel()
            log("assets installed")
        }

        if file == nil {
            let micBefore = AVCaptureDevice.authorizationStatus(for: .audio)
            log("mic auth before: \(micBefore.rawValue) (0 notDetermined 1 restricted 2 denied 3 authorized)")
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            log("mic granted \(granted)")
            guard granted else { return }
        }

        let context = AnalysisContext()
        if !words.isEmpty {
            context.contextualStrings[.general] = words
        }
        let analyzer = SpeechAnalyzer(modules: [module],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        try await analyzer.setContext(context)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        log("analyzer format \(format.map { "\($0.sampleRate)Hz ch\($0.channelCount) \($0.commonFormat.rawValue)" } ?? "nil")")
        analyzerFormat = format
        let prepStart = ContinuousClock.now
        try await analyzer.prepareToAnalyze(in: format)
        log(String(format: "prepareToAnalyze took %.0fms", prepStart.secondsElapsed * 1000))

        let resultsTask: Task<Void, Never>
        if let t = module as? SpeechTranscriber {
            resultsTask = Task { [weak self] in
                do { for try await r in t.results {
                    self?.note(text: String(r.text.characters), range: r.range, final: r.isFinal)
                } } catch { self?.log("results stream ended: \(error)") }
            }
        } else if let d = module as? DictationTranscriber {
            resultsTask = Task { [weak self] in
                do { for try await r in d.results {
                    self?.note(text: String(r.text.characters), range: r.range, final: r.isFinal)
                } } catch { self?.log("results stream ended: \(error)") }
            }
        } else {
            return
        }

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(4096))
        continuation = cont
        try await analyzer.start(inputSequence: stream)
        if let file {
            try await streamFile(file, into: cont)
        } else {
            try startEngine()
            log("listening for \(Int(seconds))s — speak now" + (words.isEmpty ? "" : "; say the words: \(words.joined(separator: ", "))"))
        }

        if file != nil {
            try await Ambient.sleep(for: .milliseconds(500))
        } else if cycle {
            try await Ambient.sleep(for: .seconds(seconds * 0.4))
            log("— stopping the audio engine (normal-mode silence) —")
            stopEngine()
            try await Ambient.sleep(for: .seconds(1.5))
            restartAt = ContinuousClock.now
            log("— restarting the audio engine —")
            try startEngine()
            try await Ambient.sleep(for: .seconds(seconds * 0.6))
        } else {
            try await Ambient.sleep(for: .seconds(seconds))
        }

        stopEngine()
        cont.finish()
        let finStart = ContinuousClock.now
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        log(String(format: "finalize took %.0fms", finStart.secondsElapsed * 1000))
        try await Ambient.sleep(for: .milliseconds(300))
        resultsTask.cancel()
        summary()
    }

    private func streamFile(_ path: String, into cont: AsyncStream<AnalyzerInput>.Continuation) async throws {
        let url = URL(fileURLWithPath: path)
        let audio = try AVAudioFile(forReading: url)
        guard let outFormat = analyzerFormat,
              let converter = AVAudioConverter(from: audio.processingFormat, to: outFormat)
        else {
            throw NSError(domain: "probe", code: 2)
        }
        let total = Double(audio.length) / audio.processingFormat.sampleRate
        log(String(format: "streaming %@ (%.1fs) at real-time pace", url.lastPathComponent, total))
        let sliceFrames = AVAudioFrameCount(audio.processingFormat.sampleRate / 10)
        var streamedFrames: AVAudioFramePosition = 0
        let wall = ContinuousClock.now
        while streamedFrames < audio.length {
            guard let slice = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: sliceFrames) else { break }
            try audio.read(into: slice, frameCount: sliceFrames)
            if slice.frameLength == 0 {
                break
            }
            streamedFrames += AVAudioFramePosition(slice.frameLength)
            let ratio = outFormat.sampleRate / audio.processingFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(slice.frameLength) * ratio) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { break }
            var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow; return nil
                }
                consumed = true; status.pointee = .haveData; return slice
            }
            if firstAudioAt == nil {
                firstAudioAt = ContinuousClock.now
            }
            if error == nil, out.frameLength > 0 {
                cont.yield(AnalyzerInput(buffer: out))
            }
            let audioClock = Double(streamedFrames) / audio.processingFormat.sampleRate
            let ahead = audioClock - wall.secondsElapsed
            if ahead > 0 {
                try await Ambient.sleep(for: .milliseconds(Int(ahead * 1000)))
            }
        }
        log("file streamed")
    }

    private func startEngine() throws {
        if onMain, !Thread.isMainThread {
            var thrown: Error?
            DispatchQueue.main.sync { do { try self.startEngine() } catch { thrown = error } }
            if let thrown {
                throw thrown
            }
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        log("formats: output \(inFormat.sampleRate)Hz ch\(inFormat.channelCount)  input \(input.inputFormat(forBus: 0).sampleRate)Hz  main=\(Thread.isMainThread)")
        guard let outFormat = analyzerFormat else { throw NSError(domain: "probe", code: 1) }
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        let startedAt = ContinuousClock.now
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            guard let self, let converter, let cont = continuation else { return }
            if firstAudioAt == nil {
                firstAudioAt = ContinuousClock.now
                self.log(String(format: "first audio buffer %.0fms after engine start", startedAt.secondsElapsed * 1000))
            }
            let ratio = outFormat.sampleRate / inFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow; return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 {
                cont.yield(AnalyzerInput(buffer: out))
            }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        log(String(format: "engine.start took %.0fms (input %.0fHz ch%d)", startedAt.secondsElapsed * 1000, inFormat.sampleRate, inFormat.channelCount))
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func note(text: String, range: CMTimeRange, final: Bool) {
        let now = ContinuousClock.now
        if firstResultAt == nil {
            firstResultAt = now
            if let a = firstAudioAt {
                log(String(format: "FIRST RESULT %.0fms after first audio", a.duration(to: now).inSeconds * 1000))
            }
        }
        if let r = restartAt, firstResultAfterRestartAt == nil, now > r {
            firstResultAfterRestartAt = now
            log(String(format: "first result after restart: %.0fms", r.duration(to: now).inSeconds * 1000))
        }
        let start = range.start.seconds
        if final {
            finalCount += 1
            settled.append((start, text))
        } else {
            volatileCount += 1
            if let prev = lastTextByStart[start], prev != text {
                revisions += 1
            }
            lastTextByStart[start] = text
            if let lastSettled = settled.last, start < lastSettled.start + 0.001 {
                settledChangedLater += 1
            }
        }
        log(String(format: "%@ [%5.2f→%5.2f] %@", final ? "FINAL   " : "volatile", start, range.end.seconds, text))
    }

    private func summary() {
        print("\n— summary —")
        if let a = firstAudioAt, let r = firstResultAt {
            print(String(format: "first result after first audio: %.0fms", a.duration(to: r).inSeconds * 1000))
        } else {
            print("no results received")
        }
        if let r = restartAt {
            if let f = firstResultAfterRestartAt {
                print(String(format: "first result after engine restart: %.0fms", r.duration(to: f).inSeconds * 1000))
            } else {
                print("no result after engine restart")
            }
        }
        print("volatile results \(volatileCount), final results \(finalCount), volatile revisions \(revisions), volatile results reaching into settled audio \(settledChangedLater)")
        let transcript = settled.map(\.text).joined(separator: " ")
        print("settled transcript: \(transcript)")
        if !words.isEmpty {
            for w in words {
                let hit = transcript.range(of: w, options: .caseInsensitive) != nil
                print("  word \(w): \(hit ? "✓ recognized" : "✕ not found")")
            }
        }
        print("SFSpeechRecognizer auth status after: \(SFSpeechRecognizer.authorizationStatus().rawValue)")
    }
}
