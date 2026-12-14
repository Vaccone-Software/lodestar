import AVFoundation
import Foundation
import LodestarLanguage

package enum Transcribe {
    enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        case empty
        case noEar

        var description: String {
            switch self {
            case let .unreadable(file): "can't read \(file) as audio"
            case .empty: "the file holds no sound"
            case .noEar: "dictation has no ear on this Mac yet (Settings › Dictation)"
            }
        }
    }

    static let rate: Double = 16000

    package static func samples(of url: URL) throws -> [Float] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(url.lastPathComponent) }
        guard file.length > 0 else { throw Failure.empty }
        let inputFormat = file.processingFormat
        let chunkFrames: AVAudioFrameCount = 65536
        let outChunkFrames = AVAudioFrameCount(ceil(Double(chunkFrames) * rate / inputFormat.sampleRate)) + 1024
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: chunkFrames),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outChunkFrames)
        else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        let estimated = Int(Double(file.length) * rate / inputFormat.sampleRate) + 1024
        var samples: [Float] = []
        samples.reserveCapacity(estimated)
        var readError: Error?
        var eof = false
        while !eof {
            var problem: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &problem) { _, outStatus in
                if eof || file.framePosition >= file.length {
                    eof = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: chunkFrames)
                } catch {
                    readError = error
                    eof = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                if input.frameLength == 0 {
                    eof = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return input
            }
            if readError != nil || problem != nil {
                throw Failure.unreadable(url.lastPathComponent)
            }
            if output.frameLength > 0, let channel = output.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            if status == .endOfStream || status == .error {
                break
            }
        }
        guard !samples.isEmpty else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        return samples
    }

    package static func names(_ asked: [String], dictation: [String]) -> [String] {
        var seen = Set<String>()
        return (asked + dictation).filter { seen.insert($0.lowercased()).inserted }
    }

    package static func answer(_ heard: Heard, ear: String, seconds: Double) -> [String: Any] {
        let words: [[String: Any]] = heard.words.map { word in
            var entry: [String: Any] = ["text": word.text]
            if let start = word.start {
                entry["start"] = start
            }
            if let end = word.end {
                entry["end"] = end
            }
            return entry
        }
        return ["ok": true, "message": heard.text,
                "result": ["text": heard.text, "ear": ear, "words": words, "seconds": seconds]]
    }
}
