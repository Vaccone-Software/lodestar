import CoreGraphics
import Foundation

public enum Glyph: String, CaseIterable, Sendable {
    case open, scroll, click, select, editor
    case refused, needsYou, breath, copied, done, layout, menuBarShown
    case pin, unpin, rename, edit, expand, save, showInFinder, moveHere, delete, neverSave
    case web, addLink, route, remove, add, undo, profilePinned, profileUnpinned, chosen, notChosen, appsAndWindows, menus
    case choose

    public struct Plane: Sendable {
        public let points: [CGPoint]
        public let accent: Bool
        public let cut: Bool
    }

    public var planes: [Plane] {
        Self.drawn[self] ?? []
    }

    public var hasAccent: Bool {
        planes.contains { $0.accent && !$0.cut }
    }

    public static let margin: CGFloat = 4

    static let gap: CGFloat = 5

    private static let drawn: [Glyph: [Plane]] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, Flattening.planes($0.parts)) })
}

private enum Paint { case ink, accent, clear }

private typealias Part = (path: CGPath, paint: Paint)

private func apart(_ back: [Part], _ front: CGPath, _ paint: Paint) -> [Part] {
    back + [(grow(front, Glyph.gap), .clear), (front, paint)]
}

private extension Glyph {
    var parts: [Part] {
        switch self {
        case .open:
            return [(star(P(50, 50), 48, 13), .ink)]
        case .scroll:
            return [(union([stroke([P(50, 34), P(50, 66)], 10, cap: .butt),
                            roundedPoly([P(50, 2), P(70, 38), P(30, 38)], [0.5, 3, 3]),
                            roundedPoly([P(50, 98), P(30, 62), P(70, 62)], [0.5, 3, 3])]), .ink)]
        case .click:
            return [(dart, .accent), (rays(P(28, 22)), .ink)]
        case .select:
            return apart([(rect(2, 30, 64, 40, 13), .ink)], spindle(P(84, 4), P(84, 96), 15), .accent)
        case .editor:
            return [(cut(rect(6, 2, 88, 62, 14), [stroke([P(24, 23), P(76, 23)], 9), stroke([P(24, 43), P(56, 43)], 9)]), .ink),
                    (roundedPoly([P(50, 70), P(70, 100), P(30, 100)], [0.5, 3, 3]), .accent)]
        case .done:
            return [(union([stroke([P(13, 54), P(37, 79)], 17), needle(P(37, 79), P(96, 8), 17)]), .ink)]
        case .copied:
            return apart([(rect(32, 4, 64, 64, 15), .ink)], rect(4, 32, 64, 64, 15), .ink)
        case .pin:
            return [(pinned(union([pinBody])), .ink)]
        case .delete:
            return [(cut(can, [stroke([P(40, 50), P(41, 80)], 7), stroke([P(60, 50), P(59, 80)], 7)]), .ink),
                    (union([rect(8, 14, 84, 12, 6), rect(36, 3, 28, 16, 6)]), .ink)]
        case .web:
            let meridian = outline(CGPath(ellipseIn: CGRect(x: 31, y: 2, width: 38, height: 96), transform: nil), 7)
            return [(cut(circle(P(50, 50), 47), [meridian, stroke([P(0, 50), P(100, 50)], 7, cap: .butt)]), .ink)]
        case .undo:
            let body = tapering([P(34, 30), P(60, 30)] + arcPts(P(60, 56), 26, -90, 90) + [P(22, 82)], 15, 2)
            return apart([(body, .ink)], roundedPoly([P(2, 30), P(38, 6), P(38, 54)], [0.5, 3, 3]), .accent)
        case .save:
            let tray = CGMutablePath(); tray.addLines(between: [P(8, 60), P(8, 90), P(92, 90), P(92, 60)])
            return [(outline(tray, 12), .ink),
                    (union([stroke([P(50, 6), P(50, 40)], 11, cap: .round), roundedPoly([P(50, 74), P(30, 38), P(70, 38)], [0.5, 3, 3])]), .ink)]
        case .appsAndWindows:
            return apart([(stroke([P(64, 64), P(92, 92)], 15), .ink)], ring(P(40, 40), 38, 12), .ink) + [(star(P(40, 40), 20, 5.5), .ink)]
        case .needsYou:
            return [(cut(triangle, [needle(P(50, 36), P(50, 66), 12), circle(P(50, 76), 6)]), .accent)]
        case .route:
            return apart([(union([stroke([P(50, 98), P(50, 64), P(30, 44)], 12), shift(turn(roundedPoly([P(50, 2), P(68, 40), P(32, 40)], [0.5, 3, 3]), P(50, 40), -45), -22, 2)]), .ink)],
                         union([stroke([P(58, 58), P(72, 44)], 12), shift(turn(roundedPoly([P(50, 2), P(68, 40), P(32, 40)], [0.5, 3, 3]), P(50, 40), 45), 22, 2)]), .accent)
        case .add:
            return [(cut(circle(P(50, 50), 47), [plus(P(50, 50), 24, 11)]), .ink)]
        case .remove:
            return [(cut(circle(P(50, 50), 47), [stroke([P(28, 50), P(72, 50)], 11)]), .ink)]
        case .refused:
            return [(union([ring(P(50, 50), 47, 13), turn(rect(10, 43.5, 80, 13, 6.5), P(50, 50), 45)]), .ink)]
        case .breath:
            return [(rect(4, 8, 52, 84, 14), .ink), (rect(65, 8, 31, 84, 12), .ink)]
        case .layout:
            return [(cut(rect(4, 10, 92, 80, 14), [stroke([P(44, 0), P(44, 100)], 7, cap: .butt), stroke([P(44, 50), P(100, 50)], 7, cap: .butt)]), .ink)]
        case .menuBarShown:
            return [(cut(rect(4, 10, 92, 80, 14), [stroke([P(0, 33), P(100, 33)], 7, cap: .butt)]), .ink)]
        case .unpin:
            let strike = turn(rect(-2, 43.5, 104, 13, 6.5), P(50, 50), 45)
            return apart([(pinned(pinBody), .ink)], strike, .ink)
        case .rename:
            return apart([(cut(rect(2, 26, 96, 48, 15), [stroke([P(18, 50), P(46, 50)], 9)]), .ink)], spindle(P(68, 6), P(68, 94), 15), .accent)
        case .edit:
            return [(turn(rect(42, 39, 54, 22, 6), P(50, 50), -45), .ink),
                    (turn(roundedPoly([P(36, 39), P(36, 61), P(0, 50)], [2, 2, 0.5]), P(50, 50), -45), .ink)]
        case .expand:
            let arrow = union([stroke([P(50, 34), P(50, 41)], 10), roundedPoly([P(50, 0), P(69, 36), P(31, 36)], [0.5, 3, 3])])
            return [(turn(arrow, P(50, 50), 45), .ink), (turn(arrow, P(50, 50), 225), .ink)]
        case .showInFinder:
            return apart([(roundedPoly([P(4, 10), P(38, 10), P(48, 22), P(94, 22), P(94, 88), P(4, 88)], [7, 4, 4, 8, 13, 13]), .ink)],
                         roundedPoly([P(18, 44), P(100, 44), P(88, 90), P(2, 90)], [6, 6, 12, 12]), .ink)
        case .moveHere:
            let bracket = CGMutablePath(); bracket.addLines(between: [P(60, 12), P(92, 12), P(92, 88), P(60, 88)])
            return [(outline(bracket, 12), .ink),
                    (union([stroke([P(6, 50), P(36, 50)], 11), roundedPoly([P(70, 50), P(34, 30), P(34, 70)], [0.5, 3, 3])]), .accent)]
        case .neverSave:
            let tray = CGMutablePath(); tray.addLines(between: [P(8, 68), P(8, 92), P(92, 92), P(92, 68)])
            return [(outline(tray, 12), .ink),
                    (union([ring(P(50, 30), 28, 10), turn(rect(24, 25, 52, 10, 5), P(50, 30), 45)]), .ink)]
        case .addLink:
            func link(_ c: CGPoint) -> CGPath { outline(turn(rect(c.x - 25, c.y - 15, 50, 30, 15), c, -45), 10) }
            let a = link(P(28, 72)), b = link(P(54, 46))
            let upperLeft = poly([P(-20, -20), P(120, -20), P(-20, 120)]), lowerRight = poly([P(120, -20), P(120, 120), P(-20, 120)])
            let chain = union([cut(a, [grow(b, 3).intersection(upperLeft, using: .winding)]), cut(b, [grow(a, 3).intersection(lowerRight, using: .winding)])])
            return apart([(chain, .ink)], plus(P(86, 14), 13, 10), .accent)
        case .profilePinned:
            return apart([(circle(P(42, 28), 20), .ink), (person(-8), .ink)], circle(P(84, 16), 13), .accent)
        case .profileUnpinned:
            return [(circle(P(50, 28), 20), .ink), (person(0), .ink)]
        case .chosen:
            return [(ring(P(50, 50), 47, 13), .ink), (circle(P(50, 50), 19), .accent)]
        case .notChosen:
            return [(ring(P(50, 50), 47, 13), .ink)]
        case .menus:
            return [(rect(4, 2, 92, 18, 9), .ink),
                    (cut(rect(14, 30, 60, 68, 13), [stroke([P(28, 48), P(60, 48)], 8), stroke([P(28, 64), P(52, 64)], 8), stroke([P(28, 80), P(58, 80)], 8)]), .ink)]
        case .choose:
            return [(roundedPoly([P(28, 42), P(50, 4), P(72, 42)], [3, 0.5, 3]), .ink), (roundedPoly([P(28, 58), P(72, 58), P(50, 96)], [3, 3, 0.5]), .ink)]
        }
    }
}

private var dart: CGPath {
    roundedPoly([P(28, 22), P(90, 50), P(60, 58), P(50, 90)], [0.5, 3, 2, 3])
}

private func rays(_ tip: CGPoint) -> CGPath {
    union([178, 226, 274].map { a in needle(pt(tip, 9, CGFloat(a)), pt(tip, 23, CGFloat(a)), 7) })
}

private var can: CGPath {
    roundedPoly([P(18, 34), P(82, 34), P(76, 96), P(24, 96)], [3, 3, 11, 11])
}

private var triangle: CGPath {
    roundedPoly([P(50, 6), P(96, 90), P(4, 90)], [10, 9, 9])
}

private var pinBody: CGPath {
    union([rect(35, 0, 30, 36, 8), rect(20, 33, 60, 13, 6.5), poly([P(44, 45), P(56, 45), P(50, 104)])])
}

private func pinned(_ p: CGPath) -> CGPath {
    turn(p, P(50, 50), 35)
}

private func person(_ dx: CGFloat) -> CGPath {
    shift(roundedPoly([P(18, 96), P(20, 68), P(40, 56), P(60, 56), P(80, 68), P(82, 96)], [6, 14, 10, 10, 14, 6]), dx, 0)
}

private enum Flattening {
    static func planes(_ parts: [Part]) -> [Glyph.Plane] {
        var out: [(points: [CGPoint], accent: Bool, cut: Bool)] = []
        for part in parts {
            for (points, hole) in regions(part.path) {
                if part.paint == .clear {
                    if !hole {
                        out.append((points, false, true))
                    }
                } else {
                    out.append((points, part.paint == .accent, hole))
                }
            }
        }
        let all = out.flatMap(\.points)
        let lo = CGPoint(x: all.map(\.x).min() ?? 0, y: all.map(\.y).min() ?? 0)
        let hi = CGPoint(x: all.map(\.x).max() ?? 100, y: all.map(\.y).max() ?? 100)
        let reach = max(50 - lo.x, hi.x - 50, 50 - lo.y, hi.y - 50)
        let fit = min(1, (50 + Glyph.margin / 2) / reach)
        return out.map { plane in
            Glyph.Plane(points: plane.points.map { CGPoint(x: 50 + ($0.x - 50) * fit, y: 50 - ($0.y - 50) * fit) },
                        accent: plane.accent, cut: plane.cut)
        }
    }

    static func regions(_ path: CGPath) -> [(points: [CGPoint], hole: Bool)] {
        let loops = polygons(path.normalized(using: .winding))
        let depths = loops.map { loop in loops.filter { other in other != loop && inside(loop[0], other) }.count }
        return zip(loops, depths).sorted { $0.1 < $1.1 }.map { ($0.0, $0.1 % 2 == 1) }
    }

    static func polygons(_ path: CGPath) -> [[CGPoint]] {
        var out: [[CGPoint]] = [], current: [CGPoint] = [], last = CGPoint.zero
        func close() {
            if current.count > 2 {
                out.append(current)
            }; current = []
        }
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: close(); current = [p[0]]; last = p[0]
            case .addLineToPoint: current.append(p[0]); last = p[0]
            case .addQuadCurveToPoint:
                for i in 1 ... 8 {
                    let t = CGFloat(i) / 8, u = 1 - t
                    current.append(CGPoint(x: u * u * last.x + 2 * u * t * p[0].x + t * t * p[1].x,
                                           y: u * u * last.y + 2 * u * t * p[0].y + t * t * p[1].y))
                }
                last = p[1]
            case .addCurveToPoint:
                for i in 1 ... 12 {
                    let t = CGFloat(i) / 12, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, e = t * t * t
                    current.append(CGPoint(x: a * last.x + b * p[0].x + c * p[1].x + e * p[2].x,
                                           y: a * last.y + b * p[0].y + c * p[1].y + e * p[2].y))
                }
                last = p[2]
            case .closeSubpath: close()
            @unknown default: break
            }
        }
        close()
        return out
    }

    static func inside(_ p: CGPoint, _ loop: [CGPoint]) -> Bool {
        var result = false, j = loop.count - 1
        for i in loop.indices {
            let a = loop[i], b = loop[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                result.toggle()
            }
            j = i
        }
        return result
    }
}

private func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x, y: y)
}

private func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> CGPath {
    let k = max(0, min(r, w / 2 - 0.01, h / 2 - 0.01))
    return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: k, cornerHeight: k, transform: nil)
}

private func poly(_ pts: [CGPoint]) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath(); return p
}

private func roundedPoly(_ pts: [CGPoint], _ radii: [CGFloat]) -> CGPath {
    let p = CGMutablePath(), n = pts.count
    p.move(to: P((pts[n - 1].x + pts[0].x) / 2, (pts[n - 1].y + pts[0].y) / 2))
    for i in 0 ..< n {
        p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: radii[i])
    }
    p.closeSubpath(); return p
}

private func stroke(_ pts: [CGPoint], _ w: CGFloat, cap: CGLineCap = .round) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts)
    return p.copy(strokingWithWidth: w, lineCap: cap, lineJoin: .round, miterLimit: 4)
}

private func outline(_ p: CGPath, _ w: CGFloat) -> CGPath {
    p.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 2)
}

private func pt(_ c: CGPoint, _ r: CGFloat, _ a: CGFloat) -> CGPoint {
    P(c.x + r * cos(a * .pi / 180), c.y + r * sin(a * .pi / 180))
}

private func star(_ c: CGPoint, _ R: CGFloat, _ r: CGFloat) -> CGPath {
    poly((0 ..< 8).map { i in pt(c, i % 2 == 0 ? R : r, -90 + CGFloat(i) * 45) })
}

private func ring(_ c: CGPoint, _ r: CGFloat, _ w: CGFloat) -> CGPath {
    circle(c, r).subtracting(circle(c, r - w), using: .winding)
}

private func plus(_ c: CGPoint, _ s: CGFloat, _ w: CGFloat) -> CGPath {
    union([rect(c.x - s, c.y - w / 2, s * 2, w, w / 2), rect(c.x - w / 2, c.y - s, w, s * 2, w / 2)])
}

private func needle(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat) -> CGPath {
    let l = max(hypot(b.x - a.x, b.y - a.y), 0.001)
    let n = P(-(b.y - a.y) / l * w / 2, (b.x - a.x) / l * w / 2)
    return union([circle(a, w / 2), poly([P(a.x + n.x, a.y + n.y), b, P(a.x - n.x, a.y - n.y)])])
}

private func spindle(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat) -> CGPath {
    let m = P((a.x + b.x) / 2, (a.y + b.y) / 2), l = max(hypot(b.x - a.x, b.y - a.y), 0.001)
    let n = P(-(b.y - a.y) / l * w / 2, (b.x - a.x) / l * w / 2)
    return poly([a, P(m.x + n.x, m.y + n.y), b, P(m.x - n.x, m.y - n.y)])
}

private func arcPts(_ c: CGPoint, _ r: CGFloat, _ a0: CGFloat, _ a1: CGFloat, _ n: Int = 40) -> [CGPoint] {
    (0 ... n).map { pt(c, r, a0 + (a1 - a0) * CGFloat($0) / CGFloat(n)) }
}

private func tapering(_ pts: [CGPoint], _ w0: CGFloat, _ w1: CGFloat) -> CGPath {
    var lengths: [CGFloat] = [0]
    for i in 1 ..< pts.count {
        lengths.append(lengths[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y))
    }
    let total = max(lengths.last ?? 1, 0.001)
    var left: [CGPoint] = [], right: [CGPoint] = []
    for i in pts.indices {
        let a = pts[max(i - 1, 0)], b = pts[min(i + 1, pts.count - 1)]
        let l = max(hypot(b.x - a.x, b.y - a.y), 0.001)
        let w = (w0 + (w1 - w0) * lengths[i] / total) / 2
        let n = P(-(b.y - a.y) / l * w, (b.x - a.x) / l * w)
        left.append(P(pts[i].x + n.x, pts[i].y + n.y)); right.append(P(pts[i].x - n.x, pts[i].y - n.y))
    }
    var shapes = [poly(left + right.reversed()).normalized(using: .winding)]
    if w0 > 1 {
        shapes.append(circle(pts[0], w0 / 2))
    }
    if w1 > 1 {
        shapes.append(circle(pts[pts.count - 1], w1 / 2))
    }
    return union(shapes)
}

private func turn(_ p: CGPath, _ c: CGPoint, _ deg: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: deg * .pi / 180).translatedBy(x: -c.x, y: -c.y); return p.copy(using: &t)!
}

private func shift(_ p: CGPath, _ dx: CGFloat, _ dy: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: dx, y: dy); return p.copy(using: &t)!
}

private func grow(_ p: CGPath, _ w: CGFloat) -> CGPath {
    p.copy(strokingWithWidth: w * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).union(p, using: .winding)
}

private func union(_ ps: [CGPath]) -> CGPath {
    ps.dropFirst().reduce(ps[0]) { $0.union($1, using: .winding) }
}

private func cut(_ a: CGPath, _ bs: [CGPath]) -> CGPath {
    bs.reduce(a) { $0.subtracting($1, using: .winding) }
}
