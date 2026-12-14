import AppKit
import SwiftUI

package enum Corners {
    /// Core Animation's continuous corner and SwiftUI's agree only up to this share of the short side; past it they part ways and a capsule stops being round.
    package static let continuousLimit: CGFloat = 1 / (2 * 1.528_664_83)

    package static func isContinuous(radius: CGFloat, size: CGSize) -> Bool {
        radius > 0 && radius <= min(size.width, size.height) * continuousLimit
    }

    package static func curve(radius: CGFloat, size: CGSize) -> CALayerCornerCurve {
        isContinuous(radius: radius, size: size) ? .continuous : .circular
    }

    package static func path(_ rect: CGRect, radius: CGFloat, transform: CGAffineTransform = .identity) -> CGPath {
        var transform = transform
        guard isContinuous(radius: radius, size: rect.size) else {
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &transform)
        }
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
        return transform.isIdentity ? shape : shape.copy(using: &transform) ?? shape
    }

    package static func bezier(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(cgPath: path(rect, radius: radius))
    }

    package static func round(_ layer: CALayer?, radius: CGFloat) {
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = curve(radius: radius, size: layer.bounds.size)
    }
}
