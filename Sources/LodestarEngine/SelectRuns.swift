import CoreGraphics
import Foundation

public enum SelectRuns {
    public struct Leaf: Equatable {
        public let id: Int
        public let text: String
        public let frame: CGRect

        public init(id: Int, text: String, frame: CGRect) {
            self.id = id
            self.text = text
            self.frame = frame
        }
    }

    public struct Fragment: Equatable {
        public let leaf: Int
        public let range: NSRange
        public let localRange: NSRange

        public init(leaf: Int, range: NSRange, localRange: NSRange) {
            self.leaf = leaf
            self.range = range
            self.localRange = localRange
        }
    }

    public struct Run: Equatable {
        public let text: String
        public let fragments: [Fragment]

        public init(text: String, fragments: [Fragment]) {
            self.text = text
            self.fragments = fragments
        }

        public func slices(of range: NSRange) -> [Fragment] {
            fragments.compactMap { fragment in
                let start = max(range.location, fragment.range.location)
                let end = min(range.location + range.length,
                              fragment.range.location + fragment.range.length)
                guard end > start else { return nil }
                let localStart = fragment.localRange.location
                    + (start - fragment.range.location)
                return Fragment(leaf: fragment.leaf,
                                range: NSRange(location: start, length: end - start),
                                localRange: NSRange(location: localStart,
                                                    length: end - start))
            }
        }
    }

    public static let lineTolerance: CGFloat = 6
    static let wordGap: CGFloat = 48
    static let blockGapFactor: CGFloat = 1.9
    static let columnOverlap: CGFloat = 0.5

    static func sharesColumn(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let narrower = min(a.width, b.width)
        return narrower > 0 && overlap / narrower >= columnOverlap
    }

    public static func merge(_ leaves: [Leaf], windows: [CGRect]) -> [Run] {
        guard !windows.isEmpty else { return merge(leaves) }
        var groups = [[Leaf]](repeating: [], count: windows.count + 1)
        for leaf in leaves {
            let center = CGPoint(x: leaf.frame.midX, y: leaf.frame.midY)
            let owner = windows.firstIndex { $0.contains(center) } ?? windows.count
            groups[owner].append(leaf)
        }
        return groups.flatMap(merge)
    }

    public static func merge(_ leaves: [Leaf]) -> [Run] {
        guard !leaves.isEmpty else { return [] }

        struct Block {
            var text: String
            var fragments: [Fragment]
            var utf16Length: Int
            var lineFrame: CGRect
            var lastMinY: CGFloat
        }
        var blocks: [Block] = []

        for leaf in leaves {
            let frame = leaf.frame
            var chosen: Int?
            var joiner = ""

            var nearestEnd = -CGFloat.infinity
            for (index, block) in blocks.enumerated() {
                let line = block.lineFrame
                guard abs(line.midY - frame.midY) <= lineTolerance else { continue }
                let gap = frame.minX - line.maxX
                guard gap >= -lineTolerance, gap <= wordGap, line.maxX > nearestEnd
                else { continue }
                nearestEnd = line.maxX
                chosen = index
                joiner = gap > 1.5 ? " " : ""
            }

            if chosen == nil {
                var nearestBottom = -CGFloat.infinity
                for (index, block) in blocks.enumerated() {
                    let line = block.lineFrame
                    let lineHeight = max(line.height, frame.height, 8)
                    let verticalGap = frame.minY - line.maxY
                    let continues = frame.minY > block.lastMinY - lineTolerance
                        && verticalGap <= lineHeight * blockGapFactor
                    guard continues, sharesColumn(line, frame),
                          line.maxY >= nearestBottom else { continue }
                    nearestBottom = line.maxY
                    chosen = index
                    joiner = "\n"
                }
            }

            let nsText = leaf.text as NSString
            if let index = chosen {
                blocks[index].text += joiner
                blocks[index].utf16Length += joiner.utf16.count
                blocks[index].lineFrame = joiner == "\n"
                    ? frame : blocks[index].lineFrame.union(frame)
                let start = blocks[index].utf16Length
                blocks[index].text += leaf.text
                blocks[index].utf16Length += nsText.length
                blocks[index].fragments.append(Fragment(
                    leaf: leaf.id,
                    range: NSRange(location: start, length: nsText.length),
                    localRange: NSRange(location: 0, length: nsText.length),
                ))
                blocks[index].lastMinY = frame.minY
            } else {
                blocks.append(Block(
                    text: leaf.text,
                    fragments: [Fragment(
                        leaf: leaf.id,
                        range: NSRange(location: 0, length: nsText.length),
                        localRange: NSRange(location: 0, length: nsText.length),
                    )],
                    utf16Length: nsText.length,
                    lineFrame: frame,
                    lastMinY: frame.minY,
                ))
            }
        }
        return blocks.map { Run(text: $0.text, fragments: $0.fragments) }
    }
}
