import Foundation

public enum Readability {
    public static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func channel(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    public static func contrast(_ a: Double, _ b: Double) -> Double {
        let (light, dark) = a > b ? (a, b) : (b, a)
        return (light + 0.05) / (dark + 0.05)
    }

    public struct RGB: Equatable, Sendable {
        public let red: Double, green: Double, blue: Double
        public init(red: Double, green: Double, blue: Double) {
            self.red = red; self.green = green; self.blue = blue
        }

        public var luminance: Double {
            Readability.luminance(red: red, green: green, blue: blue)
        }

        public func scaled(luminanceBy factor: Double) -> RGB {
            func decode(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            func encode(_ v: Double) -> Double {
                let c = min(1, max(0, v))
                return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            }
            return RGB(red: encode(decode(red) * factor), green: encode(decode(green) * factor),
                       blue: encode(decode(blue) * factor))
        }

        public var oklab: (L: Double, a: Double, b: Double) {
            func linear(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            let r = linear(red), g = linear(green), b = linear(blue)
            let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
        }

        public init(L: Double, a: Double, b: Double) {
            let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
            func encode(_ v: Double) -> Double {
                let c = min(1, max(0, v))
                return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            }
            self.init(red: encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                      green: encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                      blue: encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
        }

        public func with(lightness: Double) -> RGB {
            let lab = oklab
            return RGB(L: lightness, a: lab.a, b: lab.b)
        }

        public var lightness: Double {
            oklab.L
        }

        public var chroma: Double {
            let lab = oklab; return (lab.a * lab.a + lab.b * lab.b).squareRoot()
        }

        public var hue: Double {
            let lab = oklab
            let degrees = atan2(lab.b, lab.a) * 180 / .pi
            return degrees < 0 ? degrees + 360 : degrees
        }
    }

    public static let charcoal = RGB(red: 0.1, green: 0.1, blue: 0.1)
    public static let paper = RGB(red: 0.92, green: 0.92, blue: 0.92)

    public static let markFloor: Double = 3

    public static func flashSeconds(for text: String) -> TimeInterval {
        let floor: TimeInterval = 1.4
        let ceiling: TimeInterval = 4.0
        let extra = Double(max(0, text.count - 20)) * 0.05
        return min(ceiling, floor + extra)
    }
}
