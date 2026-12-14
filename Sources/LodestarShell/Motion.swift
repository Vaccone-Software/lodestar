import AppKit

package enum Motion {
    static let curvePoints: [Float] = [0.25, 0.1, 0.25, 1]
    package static var curve: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: curvePoints[0], curvePoints[1], curvePoints[2], curvePoints[3])
    }

    package static let meterFall: TimeInterval = 0.15
    static let knobSlide: TimeInterval = 0.12
    package static let placeRise: TimeInterval = 0.12
    package static let placeRiseScale: CGFloat = 0.96
    package static let placeRiseDrop: CGFloat = 3
    static let longest: TimeInterval = 0.15

    package static var reduced: Bool {
        Accessibility.reduceMotion()
    }

    struct Allowed {
        let what: String
        let why: String
        let how: String
        let seconds: TimeInterval
        let underReduceMotion: String
    }

    static let allowed: [Allowed] = [
        Allowed(what: "the draft's voice meter", why: "it is a level that is changing now",
                how: "follows the voice; falls back when it drops", seconds: meterFall,
                underReduceMotion: "holds still at its full length while it is listening"),
        Allowed(what: "the switch's knob", why: "a rare change of state; the travel says which way",
                how: "slides; the track's colour changes at once", seconds: knobSlide,
                underReduceMotion: "jumps"),
        Allowed(what: "a place's slab on the Settings overview", why: "the pointer has come onto a place; arriving at once read as a jolt",
                how: "rises into place, a little smaller and lower to full size; leaves at once; nothing fades", seconds: placeRise,
                underReduceMotion: "is there at once"),
    ]

    static let instant: [String] = [
        "opening and closing any surface: a bar, the draft, Keep, the pill, a chip, Settings, a sheet",
        "typing, a selection moving, a key lighting, a row becoming chosen, a press collapsing a side",
        "a list growing or shrinking as results change, a panel resizing to fit them",
        "the draft folding open or shut",
        "the keys sheet growing out of a bar, the draft or the pill, and its keys appearing",
        "a page changing in Settings or the walk",
        "a colour changing, the switch's track included",
    ]

    static var curveText: String {
        "cubic-bezier(" + curvePoints.map { String(format: "%g", Double($0)) }.joined(separator: ", ") + ")"
    }

    static func milliseconds(_ seconds: TimeInterval) -> String {
        "\(Int((seconds * 1000).rounded())) ms"
    }
}
