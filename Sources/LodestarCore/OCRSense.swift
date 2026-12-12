import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Vision's language correction is off because it "fixes" identifiers, and a copied UUID must stay exact.
public enum OCRSense {
    public struct Line {
        public let text: String
        public let frame: CGRect
        let candidate: VNRecognizedText
        let windowFrame: CGRect

        public func rects(for range: NSRange) -> [CGRect] {
            guard let stringRange = Range(range, in: text) else { return [] }
            guard let observation = try? candidate.boundingBox(for: stringRange) else {
                return [frame]
            }
            return [OCRSense.mapped(observation.boundingBox, in: windowFrame)]
        }
    }

    static func mapped(_ box: CGRect, in windowFrame: CGRect) -> CGRect {
        CGRect(x: windowFrame.minX + box.minX * windowFrame.width,
               y: windowFrame.minY + (1 - box.maxY) * windowFrame.height,
               width: box.width * windowFrame.width,
               height: box.height * windowFrame.height)
    }

    public enum Level {
        case fast
        case accurate
    }

    public static func recognize(image: CGImage, windowFrame: CGRect,
                                 level: Level = .accurate) -> [Line]
    {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .fast ? .fast : .accurate
        request.usesLanguageCorrection = false
        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = true
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observations = request.results else { return [] }
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            return Line(text: candidate.string,
                        frame: mapped(observation.boundingBox, in: windowFrame),
                        candidate: candidate,
                        windowFrame: windowFrame)
        }
    }

    public static func readText(imageData: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let lines = recognize(image: image, windowFrame: frame, level: .accurate)
        guard !lines.isEmpty else { return nil }
        let sorted = lines.sorted { a, b in
            let dy = a.frame.minY - b.frame.minY
            if abs(dy) > 4 {
                return dy < 0
            }
            return a.frame.minX < b.frame.minX
        }
        return sorted.map(\.text).joined(separator: "\n")
    }

    public static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public struct Grounding {
        let haystacks: [String]

        public init(_ candidates: [String]) {
            haystacks = candidates.map(OCRSense.normalized)
        }

        public func repair(_ span: String) -> String? {
            let target = normalized(span)
            guard target.count >= 4 else { return nil }
            for haystack in haystacks where haystack.contains(target) {
                return span
            }
            let anchors = target.split(separator: " ")
                .filter { $0.count >= 5 }
                .sorted { $0.count > $1.count }
            for anchor in anchors {
                guard let targetAnchor = target.range(of: String(anchor)) else { continue }
                let lead = target.distance(from: target.startIndex,
                                           to: targetAnchor.lowerBound)
                var candidates: Set<String> = []
                for haystack in haystacks {
                    var from = haystack.startIndex
                    while let anchorRange = haystack.range(of: String(anchor),
                                                           range: from ..< haystack.endIndex)
                    {
                        from = haystack.index(after: anchorRange.lowerBound)
                        guard let start = haystack.index(anchorRange.lowerBound,
                                                         offsetBy: -lead,
                                                         limitedBy: haystack.startIndex),
                            let end = haystack.index(start, offsetBy: target.count,
                                                     limitedBy: haystack.endIndex)
                        else { continue }
                        let window = String(haystack[start ..< end])
                        guard window.count == target.count else { continue }
                        let mismatches = zip(window, target).filter { $0.0 != $0.1 }.count
                        if mismatches == 0 {
                            return span
                        }
                        if Double(mismatches) / Double(target.count) <= 0.15 {
                            candidates.insert(window)
                        }
                    }
                }
                guard candidates.isEmpty else {
                    guard !span.contains("\n"), candidates.count == 1 else { return nil }
                    return candidates.first
                }
            }
            return nil
        }
    }

    public static func ground(_ span: String, in candidates: [String]) -> String? {
        Grounding(candidates).repair(span)
    }

    static func foldConfusables(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var previous: Character?
        for character in text.lowercased() {
            let folded: Character = switch character {
            case "l", "i", "|", "1", "!", "í", "ì": "1"
            case "o", "0", "ø", "º": "0"
            case "s", "5", "$": "5"
            case "z", "2": "2"
            case "b", "8": "8"
            case "g", "6", "9", "q": "6"
            case "\u{2018}", "\u{2019}", "`", "'": "'"
            case "\u{201C}", "\u{201D}", "\"": "\""
            case "\u{2013}", "\u{2014}", "-", "_": "-"
            case ",", ".": "."
            default: character
            }
            if folded == "n", previous == "r" {
                out.removeLast()
                out.append("m")
                previous = "m"
                continue
            }
            out.append(folded)
            previous = folded
        }
        return out
    }

    public static func agrees(_ first: String, _ second: String) -> Bool {
        let a = foldConfusables(normalized(first))
        let b = foldConfusables(normalized(second))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b {
            return true
        }
        let allowance = max(1, a.count / 10)
        guard abs(a.count - b.count) <= allowance else { return false }
        return editDistance(Array(a), Array(b), cap: allowance) <= allowance
    }

    public static func reconcile(pixel: String, app: String) -> String? {
        let appGlyphs = foldedGlyphs(app)
        let pixelGlyphs = foldedGlyphs(pixel)
        guard !appGlyphs.isEmpty, !pixelGlyphs.isEmpty else { return nil }
        let a = appGlyphs.map(\.glyph)
        let p = pixelGlyphs.map(\.glyph)
        if p.count <= a.count {
            for offset in 0 ... (a.count - p.count) where a[offset ..< offset + p.count].elementsEqual(p) {
                let start = appGlyphs[offset].range.lowerBound
                let end = appGlyphs[offset + p.count - 1].range.upperBound
                return String(app[start ..< end])
            }
        }
        guard a.count == p.count else { return nil }
        let allowance = max(1, p.count / 10)
        return editDistance(a, p, cap: allowance) <= allowance ? app : nil
    }

    static func foldedGlyphs(_ text: String) -> [(glyph: Character, range: Range<String.Index>)] {
        var out: [(glyph: Character, range: Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            if character.isWhitespace {
                index = next; continue
            }
            let folded = foldConfusables(String(character)).first ?? character
            if folded == "n", let last = out.last, last.glyph == "r" {
                out[out.count - 1] = (glyph: "m", range: last.range.lowerBound ..< next)
            } else {
                out.append((glyph: folded, range: index ..< next))
            }
            index = next
        }
        return out
    }

    static func editDistance(_ x: [Character], _ y: [Character], cap: Int) -> Int {
        if x.isEmpty {
            return y.count
        }
        if y.isEmpty {
            return x.count
        }
        var previous = Array(0 ... y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1 ... x.count {
            current[0] = i
            var rowMin = i
            for j in 1 ... y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > cap {
                return cap + 1
            }
            swap(&previous, &current)
        }
        return previous[y.count]
    }

    public static func repairTokens(_ text: String) -> String {
        var out = ""
        var token = ""
        func flush() {
            guard !token.isEmpty else { return }
            let digits = token.filter(\.isNumber).count
            let letters = token.filter(\.isLetter).count
            let confusable = token.filter { "lIOo".contains($0) }.count
            if letters > 0, confusable == letters, digits >= 2 * letters {
                token = String(token.map { character -> Character in
                    switch character {
                    case "l", "I": "1"
                    case "O", "o": "0"
                    default: character
                    }
                })
            }
            out += token
            token = ""
        }
        for character in text {
            if character.isLetter || character.isNumber {
                token.append(character)
            } else {
                flush(); out.append(character)
            }
        }
        flush()
        return out
    }

    public static func resolveConfusables(_ candidates: [String]) -> String? {
        guard let first = candidates.first else { return nil }
        func penalty(_ text: String) -> Int {
            var total = 0
            var token = ""
            func score() {
                let digits = token.filter(\.isNumber).count
                let letters = token.filter(\.isLetter).count
                if digits > 0, letters > 0 {
                    let confusableLetters = token.filter { "lIOo".contains($0) }.count
                    let confusableDigits = token.filter { "01".contains($0) }.count
                    if confusableLetters == letters, digits >= 2 * letters {
                        total += letters
                    }
                    if confusableDigits == digits, letters >= 2 * digits {
                        total += digits
                    }
                }
                token = ""
            }
            for character in text {
                if character.isLetter || character.isNumber {
                    token.append(character)
                } else {
                    score()
                }
            }
            score()
            return total
        }
        var best = first
        var bestPenalty = penalty(first)
        for candidate in candidates.dropFirst() {
            let value = penalty(candidate)
            if value < bestPenalty {
                best = candidate; bestPenalty = value
            }
        }
        return repairTokens(best)
    }

    public static func reread(image: CGImage, rect: CGRect, windowFrame: CGRect,
                              scale: CGFloat = 3) -> String?
    {
        guard windowFrame.width > 0, windowFrame.height > 0 else { return nil }
        let sx = CGFloat(image.width) / windowFrame.width
        let sy = CGFloat(image.height) / windowFrame.height
        let pad: CGFloat = 4
        let crop = CGRect(x: (rect.minX - windowFrame.minX - pad) * sx,
                          y: (rect.minY - windowFrame.minY - pad) * sy,
                          width: (rect.width + pad * 2) * sx,
                          height: (rect.height + pad * 2) * sy)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !crop.isEmpty, crop.width >= 4, crop.height >= 4,
              let cropped = image.cropping(to: crop) else { return nil }
        let density = max(1, max(sx, sy))
        let effectiveScale = max(1, scale / density)
        let maxDim: CGFloat = 4096
        let rawW = CGFloat(cropped.width) * effectiveScale
        let rawH = CGFloat(cropped.height) * effectiveScale
        let clamp = min(1, maxDim / max(1, max(rawW, rawH)))
        let width = max(1, Int((rawW * clamp).rounded()))
        let height = max(1, Int((rawH * clamp).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let big = context.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: big, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observations = request.results, !observations.isEmpty else { return nil }
        let sorted = observations.sorted { a, b in
            let tolerance = max(a.boundingBox.height, b.boundingBox.height) * 0.5
            if abs(a.boundingBox.midY - b.boundingBox.midY) > tolerance {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        var lines: [String] = []
        var previous: VNRecognizedTextObservation?
        for observation in sorted {
            guard let text = resolveConfusables(observation.topCandidates(3).map(\.string)),
                  !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let previous,
               abs(previous.boundingBox.midY - observation.boundingBox.midY)
               <= max(previous.boundingBox.height, observation.boundingBox.height) * 0.5
            {
                let gap = observation.boundingBox.minX - previous.boundingBox.maxX
                let spaceWidth = observation.boundingBox.height * 0.3
                lines[lines.count - 1] += (gap > spaceWidth ? " " : "") + text
            } else {
                lines.append(text)
            }
            previous = observation
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    public static func overlay(reading: String, onto first: String) -> String? {
        let glyphs = Array(reading.filter { !$0.isWhitespace })
        var out = ""
        var index = 0
        for character in first {
            if character.isWhitespace {
                out.append(character)
            } else {
                guard index < glyphs.count else { return nil }
                out.append(glyphs[index])
                index += 1
            }
        }
        return index == glyphs.count ? out : nil
    }
}
