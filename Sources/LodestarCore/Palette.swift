import Foundation

public enum Palette {
    public struct Steps: Equatable, Sendable {
        public let ground: Readability.RGB
        public let pane: Readability.RGB
        public let key: Readability.RGB
        public let side: Readability.RGB
        public let ink: Readability.RGB
        public let quietInk: Readability.RGB
        public let slab: Readability.RGB
        public let slabSide: Readability.RGB
        public let hairlineAlpha: Double
        public let orange: Readability.RGB
        public let wellDrop: Double
        public let wellStopsAtGround: Bool
        public let wellEdgeAlpha: Double
        public var wellFocusedEdgeAlpha: Double {
            wellEdgeAlpha * 2
        }

        public let isDark: Bool
        public let well: Readability.RGB
        private let chosenLetter: Readability.RGB?
        public var letterOnOrange: Readability.RGB {
            chosenLetter ?? Palette.letter(on: orange)
        }

        public init(ground: Readability.RGB, pane: Readability.RGB, key: Readability.RGB, side: Readability.RGB,
                    ink: Readability.RGB, quietInk: Readability.RGB, slab: Readability.RGB,
                    slabSide: Readability.RGB, hairlineAlpha: Double, orange: Readability.RGB,
                    wellDrop: Double, wellStopsAtGround: Bool, wellEdgeAlpha: Double, isDark: Bool,
                    well: Readability.RGB? = nil, letterOnOrange: Readability.RGB? = nil)
        {
            self.ground = ground; self.pane = pane; self.key = key; self.side = side
            self.ink = ink; self.quietInk = quietInk; self.slab = slab; self.slabSide = slabSide
            self.hairlineAlpha = hairlineAlpha; self.orange = orange
            self.wellDrop = wellDrop; self.wellStopsAtGround = wellStopsAtGround
            self.wellEdgeAlpha = wellEdgeAlpha; self.isDark = isDark
            self.well = well ?? {
                let lowered = pane.lightness - wellDrop
                return pane.with(lightness: wellStopsAtGround ? max(ground.lightness, lowered) : lowered)
            }()
            chosenLetter = letterOnOrange
        }

        public var all: [Readability.RGB] {
            [ground, pane, key, side, ink, quietInk, slab, slabSide, orange]
        }
    }

    public static let night = Steps(
        ground: rgb(0x120F0C), pane: rgb(0x1D1916), key: rgb(0x2B2622), side: rgb(0x110E0C),
        ink: rgb(0xF1EBE2), quietInk: rgb(0xA99F92), slab: rgb(0xF1E8DF), slabSide: rgb(0xADA093),
        hairlineAlpha: 0.08, orange: rgb(0xFA5617), wellDrop: 0.04, wellStopsAtGround: true, wellEdgeAlpha: 0.12, isDark: true,
    )

    public static let clay = Steps(
        ground: rgb(0xEDE4DA), pane: rgb(0xF6EFE8), key: rgb(0xFCF8F4), side: rgb(0xDCCEC1),
        ink: rgb(0x1E1814), quietInk: rgb(0x66584E), slab: rgb(0x2A221D), slabSide: rgb(0x120D0A),
        hairlineAlpha: 0.10, orange: rgb(0xC83500), wellDrop: 0.05, wellStopsAtGround: false, wellEdgeAlpha: 0.14, isDark: false,
    )

    public struct Desk: Equatable, Sendable {
        public let window: Readability.RGB
        public let sidebar: Readability.RGB
        public let chosen: Readability.RGB
        public let line: Readability.RGB
        public let ink: Readability.RGB
        public let quietInk: Readability.RGB
        public let button: Readability.RGB
        public let buttonPressed: Readability.RGB
        public let buttonInk: Readability.RGB
        public let lights: [Readability.RGB]
    }

    private static let lights = [rgb(0xFF5F57), rgb(0xFEBC2E), rgb(0x28C840)]

    public static let deskDay = Desk(
        window: rgb(0xFFFFFF), sidebar: rgb(0xF5F5F7), chosen: rgb(0xE4E4E8), line: rgb(0xE5E5E5), ink: rgb(0x1D1D1F),
        quietInk: rgb(0x5C5C61), button: rgb(0x0068DA), buttonPressed: rgb(0x0053AE), buttonInk: rgb(0xFFFFFF), lights: lights,
    )

    public static let deskNight = Desk(
        window: rgb(0x1E1E20), sidebar: rgb(0x2A2A2D), chosen: rgb(0x3F3F43), line: rgb(0x39393B), ink: rgb(0xF5F5F7),
        quietInk: rgb(0xA1A1A6), button: rgb(0x0068DA), buttonPressed: rgb(0x0053AE), buttonInk: rgb(0xFFFFFF), lights: lights,
    )

    public static func letter(on fill: Readability.RGB) -> Readability.RGB {
        letter(on: fill, face: clay.key, ink: clay.ink)
    }

    public static func letter(on fill: Readability.RGB, face: Readability.RGB, ink: Readability.RGB) -> Readability.RGB {
        let onFace = Readability.contrast(face.luminance, fill.luminance)
        let onInk = Readability.contrast(ink.luminance, fill.luminance)
        return onFace >= onInk ? face : ink
    }

    static func rgb(_ hex: Int) -> Readability.RGB {
        Readability.RGB(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                        blue: Double(hex & 0xFF) / 255)
    }
}
