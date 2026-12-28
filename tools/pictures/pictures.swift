import AppKit

func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x, y: y)
}

func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
}

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> CGPath {
    let k = max(0, min(r, w / 2 - 0.01, h / 2 - 0.01))
    return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: k, cornerHeight: k, transform: nil)
}

func poly(_ pts: [CGPoint]) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath(); return p
}

func roundedPoly(_ pts: [CGPoint], _ radii: [CGFloat]) -> CGPath {
    let p = CGMutablePath(), n = pts.count
    p.move(to: P((pts[n - 1].x + pts[0].x) / 2, (pts[n - 1].y + pts[0].y) / 2))
    for i in 0 ..< n {
        p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: radii[i])
    }
    p.closeSubpath(); return p
}

func stroke(_ pts: [CGPoint], _ w: CGFloat) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts)
    return p.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 4)
}

func pt(_ c: CGPoint, _ r: CGFloat, _ a: CGFloat) -> CGPoint {
    P(c.x + r * cos(a * .pi / 180), c.y + r * sin(a * .pi / 180))
}

func star(_ c: CGPoint, _ R: CGFloat, _ r: CGFloat) -> CGPath {
    poly((0 ..< 8).map { i in pt(c, i % 2 == 0 ? R : r, -90 + CGFloat(i) * 45) })
}

func wave(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, _ amp: CGFloat, _ period: CGFloat, _ w: CGFloat) -> CGPath {
    stroke((0 ... 80).map { i in
        let x = x0 + (x1 - x0) * CGFloat(i) / 80
        return P(x, y + sin((x - x0) / period * 2 * .pi) * amp)
    }, w)
}

func leaf(_ b: CGPoint, _ t: CGPoint, _ w: CGFloat) -> CGPath {
    let d = P(t.x - b.x, t.y - b.y), l = hypot(d.x, d.y), n = P(-d.y / l, d.x / l)
    func at(_ f: CGFloat, _ s: CGFloat) -> CGPoint {
        P(b.x + d.x * f + n.x * s, b.y + d.y * f + n.y * s)
    }
    let p = CGMutablePath(); p.move(to: b)
    p.addCurve(to: t, control1: at(0.2, w), control2: at(0.7, w))
    p.addCurve(to: b, control1: at(0.75, -w * 0.45), control2: at(0.25, -w * 0.45))
    p.closeSubpath(); return p
}

func needle(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat) -> CGPath {
    let l = max(hypot(b.x - a.x, b.y - a.y), 0.001), n = P(-(b.y - a.y) / l * w / 2, (b.x - a.x) / l * w / 2)
    return union([circle(a, w / 2), poly([P(a.x + n.x, a.y + n.y), b, P(a.x - n.x, a.y - n.y)])])
}

func turn(_ p: CGPath, _ c: CGPoint, _ deg: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: deg * .pi / 180).translatedBy(x: -c.x, y: -c.y); return p.copy(using: &t)!
}

func scaled(_ p: CGPath, _ s: CGFloat, _ dx: CGFloat, _ dy: CGFloat) -> CGPath {
    var t = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: dx, ty: dy); return p.copy(using: &t)!
}

func moved(_ p: CGPath, _ v: CGPoint) -> CGPath {
    var t = CGAffineTransform(translationX: v.x, y: v.y); return p.copy(using: &t)!
}

func grow(_ p: CGPath, _ w: CGFloat) -> CGPath {
    p.copy(strokingWithWidth: w * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).union(p, using: .winding)
}

func union(_ ps: [CGPath]) -> CGPath {
    ps.dropFirst().reduce(ps[0]) { $0.union($1, using: .winding) }
}

func cut(_ a: CGPath, _ bs: [CGPath]) -> CGPath {
    bs.reduce(a) { $0.subtracting($1, using: .winding) }
}

func meet(_ a: CGPath, _ b: CGPath) -> CGPath {
    a.intersection(b, using: .winding)
}

func lines(_ x: CGFloat, _ ys: [CGFloat], _ ws: [CGFloat], _ w: CGFloat = 3.4) -> CGPath {
    union(zip(ys, ws).map { y, l in stroke([P(x, y), P(x + l, y)], w) })
}

enum Paint { case ink, accent, ground }
struct Mass { let path: CGPath; let paint: Paint }
func ink(_ p: CGPath) -> [Mass] {
    [Mass(path: p, paint: .ink)]
}

func lit(_ p: CGPath) -> [Mass] {
    [Mass(path: p, paint: .accent)]
}

let gap: CGFloat = 2.4
func apart(_ front: [Mass]) -> [Mass] {
    front.map { Mass(path: grow($0.path, gap), paint: .ground) } + front
}

struct Look {
    let night: Bool
    let ink, accent: CGColor
}

func hex(_ h: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: 1)
}

let day = Look(night: false, ink: hex(0x231B16), accent: hex(0xE8480C))
let night = Look(night: true, ink: hex(0xF1EBE2), accent: hex(0xFA5617))

func draw(_ masses: [Mass], look: Look, in ctx: CGContext) {
    for mass in masses {
        ctx.addPath(mass.path)
        switch mass.paint {
        case .ink: ctx.setFillColor(look.ink); ctx.fillPath()
        case .accent: ctx.setFillColor(look.accent); ctx.fillPath()
        case .ground: ctx.saveGState(); ctx.setBlendMode(.clear); ctx.fillPath(); ctx.restoreGState()
        }
    }
}

let pictures: [(file: String, folder: String, masses: [Mass])] = {
    let bars: [CGFloat] = [4, 9, 14, 8, 16, 11, 6, 12, 7, 3]
    var keyGrid: [CGPath] = []
    for r in 0 ..< 2 {
        for c in 0 ..< 5 {
            keyGrid.append(rect(6 + CGFloat(c) * 7.2, 20 + CGFloat(r) * 7.6, 5.2, 5.2, 1.6))
        }
    }
    let leftGrid = union(keyGrid)
    let pointer = roundedPoly([P(40, 10), P(40, 62), P(52, 50), P(62, 70), P(70, 66), P(60, 46), P(76, 46)], [0, 3.2, 1, 3.2, 3.2, 1, 3.2])
    let route = rect(50, 17, 44, 36, 8)
    let key = rect(66, 38, 19, 19, 5.5)
    let pot = roundedPoly([P(30, 55), P(70, 55), P(64, 73), P(36, 73)], [3, 3, 7, 7])
    return [
        ("place-general", "places",
         ink(rect(18, 3, 64, 42, 8)) + apart(lit(star(P(50, 24), 15, 4.2)))
             + ink(cut(rect(6, 51, 88, 11, 5.5), [stroke([P(42, 56.5), P(58, 56.5)], 3)]))),
        ("door-write", "doors",
         ink(cut(rect(8, 5, 80, 62, 10), [
             lines(18, [17, 28, 39, 57], [60, 50, 58, 38]),
         ])) + [Mass(path: grow(wave(38, 62, 47.5, 1.7, 6, 2.2), 1.1), paint: .ground)] + lit(wave(38, 62, 47.5, 1.7, 6, 2.2))),
        ("door-switch", "doors",
         ink(cut(rect(4, 4, 56, 40, 9), [circle(P(13, 12), 2.2), circle(P(20, 12), 2.2), circle(P(27, 12), 2.2)]))
             + apart(ink(cut(rect(28, 20, 64, 46, 9), [lines(37, [37, 47, 57], [20, 14, 18])])))
             + apart(lit(cut(key, [star(P(75.5, 47.5), 7, 2.1)])))),
        ("door-keep", "doors",
         ink(cut(rect(28, 3, 64, 38, 9), [lines(52, [13], [28])]))
             + apart(ink(cut(rect(8, 23, 64, 44, 9), [lines(40, [35, 45, 55], [24, 18, 22])])))
             + apart(lit(rect(16, 32, 16, 16, 4.5)))),
        ("door-speak", "doors",
         ink(cut(rect(6, 21, 88, 30, 15), [union(bars.enumerated().map { i, h in
             stroke([P(40 + CGFloat(i) * 5, 36 - h / 2), P(40 + CGFloat(i) * 5, 36 + h / 2)], 2.6)
         })])) + apart(lit(circle(P(22, 36), 8)))),
        ("place-operate", "places",
         ink(cut(rect(6, 24, 44, 42, 10), [stroke([P(19, 50), P(28, 40), P(37, 50)], 4.6)]))
             + lit(scaled(pointer, 0.7, 59 - 40 * 0.7, 18 - 10 * 0.7))),
        ("place-web", "places",
         ink(rect(56, 4, 40, 28, 7))
             + apart(ink(cut(meet(route, rect(50, 17 + 9 + gap, 44, 36)), [lines(58, [36.5, 44.5], [24, 16], 3)])))
             + apart(lit(meet(route, rect(50, 17, 44, 9))))
             + ink(cut(rect(2, 28, 28, 13, 6.5), [circle(P(9.5, 34.5), 2.2), stroke([P(15.5, 34.5), P(23, 34.5)], 2.6)]))
             + ink(needle(P(37, 34.5), P(47, 34.5), 7))),
        ("place-keys", "places",
         ink(turn(cut(rect(2, 15, 42, 34, 8.4), [leftGrid, rect(26, 37, 12, 6, 1.8)]), P(23, 32), 6))
             + ink(turn(cut(rect(54, 15, 42, 34, 8.4), [moved(leftGrid, P(52, 0))]), P(75, 32), -6))
             + apart(lit(turn(rect(58, 36, 18, 8, 3), P(75, 32), -6)))),
        ("place-observations", "places",
         ink(union([pot, needle(P(50, 57), P(50, 27), 7)]))
             + ink(leaf(P(43.5, 43), P(7, 11), 15)) + lit(leaf(P(56.5, 39), P(94, 3), -16))),
    ]
}()

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "packaging")
let pixels = (w: 768, h: 576)
for picture in pictures {
    for look in [night, day] {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: pixels.w, height: pixels.h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(pixels.w) / 100
        ctx.translateBy(x: 0, y: CGFloat(pixels.h)); ctx.scaleBy(x: scale, y: -scale)
        draw(picture.masses, look: look, in: ctx)
        let name = picture.file + (look.night ? "" : "-sand")
        let url = out.appendingPathComponent(picture.folder).appendingPathComponent(name + ".png")
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try! rep.representation(using: .png, properties: [:])!.write(to: url)
        print(url.path)
    }
}
