import AppKit
@testable import LodestarShell
import QuartzCore
import XCTest

final class CornersTests: XCTestCase {
    private func coverage(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> [UInt8] {
        let scale = 4
        let context = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
                                bytesPerRow: width * scale * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        draw(context)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return stride(from: 3, to: width * height * scale * scale * 4, by: 4).map { bytes[$0] }
    }

    private func mismatches(width: CGFloat, height: CGFloat, radius: CGFloat) -> Int {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let layer = CALayer()
        layer.frame = rect
        layer.backgroundColor = CGColor(gray: 1, alpha: 1)
        Corners.round(layer, radius: radius)
        let drawnByLayer = coverage(Int(width), Int(height)) { layer.render(in: $0) }
        let drawnByPath = coverage(Int(width), Int(height)) {
            $0.addPath(Corners.path(rect, radius: radius))
            $0.setFillColor(CGColor(gray: 1, alpha: 1))
            $0.fillPath()
        }
        return zip(drawnByLayer, drawnByPath).count { abs(Int($0) - Int($1)) > 24 }
    }

    func testALayerAndItsDrawnOutlineShareOneCorner() {
        for (width, height, radius) in [(640.0, 300.0, 22.0), (200.0, 48.0, 10.0), (300.0, 44.0, 14.0),
                                        (300.0, 44.0, 18.0), (300.0, 44.0, 22.0), (40.0, 40.0, 20.0)]
        {
            XCTAssertEqual(mismatches(width: width, height: height, radius: radius), 0,
                           "\(width)×\(height) at \(radius)")
        }
    }

    func testAPaneIsContinuousAndAPillStaysRound() {
        XCTAssertEqual(Corners.curve(radius: BarTheme.surfaceRadius, size: CGSize(width: 640, height: 300)), .continuous)
        XCTAssertEqual(Corners.curve(radius: BarTheme.pillHeight / 2, size: CGSize(width: 300, height: BarTheme.pillHeight)),
                       .circular)
    }
}
