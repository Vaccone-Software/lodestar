import Foundation

public enum EyeComfort {
    public static let full = 1.0
    public static let evening = 0.96
    public static let lateEvening = 0.88
    public static let bedtime = 0.80
    public static let darkBedtime = 0.65

    public static let firstEase: TimeInterval = 3600
    public static let secondEase: TimeInterval = 7200
    public static let bedtimeEase: TimeInterval = 5400
    public static let morningEase: TimeInterval = 7200

    public static let beat: TimeInterval = 300

    public static let bedtimeAfterSunset: TimeInterval = 4 * 3600
    public static let earliestBedtime: TimeInterval = 21.5 * 3600
    public static let latestBedtime: TimeInterval = 24.5 * 3600

    public static let polarSunrise: TimeInterval = 7 * 3600
    public static let polarSunset: TimeInterval = 21 * 3600

    public struct Times: Equatable, Sendable {
        public var sunrise: Date
        public var sunset: Date
        public var bedtime: Date
    }

    public static func times(onDayOf date: Date, at place: Coordinate, in zone: TimeZone) -> Times {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for: date)
        func wall(_ seconds: TimeInterval) -> Date {
            var parts = calendar.dateComponents([.year, .month, .day], from: midnight)
            parts.hour = Int(seconds / 3600)
            parts.minute = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
            return calendar.date(from: parts) ?? midnight.addingTimeInterval(seconds)
        }
        func sinceMidnight(_ instant: Date) -> TimeInterval {
            let clock = calendar.dateComponents([.hour, .minute, .second], from: instant)
            let days = calendar.dateComponents([.day], from: midnight, to: calendar.startOfDay(for: instant)).day ?? 0
            return TimeInterval(days * 86400 + (clock.hour ?? 0) * 3600 + (clock.minute ?? 0) * 60 + (clock.second ?? 0))
        }
        let sunrise: Date, sunset: Date
        switch Sun.day(containing: date, at: place, in: zone) {
        case let .rises(up, down): (sunrise, sunset) = (up, down)
        case .polarDay, .polarNight: (sunrise, sunset) = (wall(polarSunrise), wall(polarSunset))
        }
        let after = sinceMidnight(sunset) + bedtimeAfterSunset
        return Times(sunrise: sunrise, sunset: sunset,
                     bedtime: wall(min(max(after, earliestBedtime), latestBedtime)))
    }

    public static func level(at date: Date, place: Coordinate, zone: TimeZone) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func day(_ offset: Int) -> Times {
            let moved = calendar.date(byAdding: .day, value: offset, to: date) ?? date.addingTimeInterval(Double(offset) * 86400)
            return times(onDayOf: moved, at: place, in: zone)
        }
        let yesterday = day(-1), today = day(0), tomorrow = day(1)
        return min(night(of: yesterday, wakingAt: today.sunrise, at: date),
                   night(of: today, wakingAt: tomorrow.sunrise, at: date))
    }

    static func night(of evening: Times, wakingAt wake: Date, at date: Date) -> Double {
        guard date > evening.sunset else { return full }
        let bedAfter = evening.bedtime.timeIntervalSince(evening.sunset)
        func overnight(_ instant: Date) -> Double {
            level(secondsAfterSunset: instant.timeIntervalSince(evening.sunset), secondsToBedtime: bedAfter)
        }
        guard date >= wake else { return overnight(date) }
        let from = overnight(wake)
        let along = min(1, max(0, date.timeIntervalSince(wake) / morningEase))
        let shaped = along + 0.05 * (smooth(along) - along)
        return from * pow(full / from, shaped)
    }

    public static func level(secondsAfterSunset t: TimeInterval, secondsToBedtime: TimeInterval) -> Double {
        let lateStart = firstEase + secondEase
        let deepStart = max(secondsToBedtime, lateStart)
        if t <= 0 {
            return full
        }
        if t < firstEase {
            return full + (evening - full) * smooth(t / firstEase)
        }
        if t < lateStart {
            return evening + (lateEvening - evening) * smooth((t - firstEase) / secondEase)
        }
        if t < deepStart {
            return lateEvening
        }
        if t < deepStart + bedtimeEase {
            return lateEvening + (bedtime - lateEvening) * smooth((t - deepStart) / bedtimeEase)
        }
        return bedtime
    }

    public static func dark(_ level: Double) -> Double {
        full - (full - min(full, max(bedtime, level))) * (full - darkBedtime) / (full - bedtime)
    }

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    public static let inkFloor = 7.0
    public static let quietInkFloor = 4.5
    public static let orangeTextFloor = 4.5
    public static let litFillFloor = 3.0
    static let margin = 0.01

    public static let deepestChromaCut = 0.10

    public static func steps(_ look: Palette.Steps, level raw: Double) -> Palette.Steps {
        let level = min(full, max(bedtime, raw))
        guard level < full else { return look }
        return look.isDark ? darkLook(look, level: level) : lightLook(look, level: level)
    }

    private static func lightLook(_ look: Palette.Steps, level: Double) -> Palette.Steps {
        let ground = look.ground.scaled(luminanceBy: level)
        let pane = look.pane.scaled(luminanceBy: level)
        let key = look.key.scaled(luminanceBy: level)
        let side = look.side.scaled(luminanceBy: level)
        let well = look.well.scaled(luminanceBy: level)
        let surfaces = [pane, key, ground, well]
        let ink = deepened(look.ink, over: surfaces, floor: inkFloor)
        let quiet = deepened(look.quietInk, over: surfaces, floor: quietInkFloor)
        let calm = deepestChromaCut * (full - level) / (full - bedtime)
        let orange = calmed(look.orange, by: calm, text: pane, letter: key)
        return Palette.Steps(
            ground: ground, pane: pane, key: key, side: side, ink: ink, quietInk: quiet,
            slab: look.slab, slabSide: look.slabSide, hairlineAlpha: look.hairlineAlpha, orange: orange,
            wellDrop: look.wellDrop, wellStopsAtGround: look.wellStopsAtGround, wellEdgeAlpha: look.wellEdgeAlpha,
            isDark: false, well: well, letterOnOrange: key,
        )
    }

    private static func darkLook(_ look: Palette.Steps, level: Double) -> Palette.Steps {
        let surfaces = [look.pane, look.key, look.ground, look.well]
        let light = dark(level)
        let ink = dimmed(look.ink, to: light, over: surfaces, floor: inkFloor)
        let quiet = dimmed(look.quietInk, to: light, over: surfaces, floor: quietInkFloor)
        let orange = dimmedOrange(look.orange, to: light, text: look.pane)
        return Palette.Steps(
            ground: look.ground, pane: look.pane, key: look.key, side: look.side, ink: ink, quietInk: quiet,
            slab: look.slab.scaled(luminanceBy: level), slabSide: look.slabSide.scaled(luminanceBy: level),
            hairlineAlpha: look.hairlineAlpha, orange: orange, wellDrop: look.wellDrop,
            wellStopsAtGround: look.wellStopsAtGround, wellEdgeAlpha: look.wellEdgeAlpha, isDark: true,
            well: look.well,
        )
    }

    static func contrast(_ a: Readability.RGB, _ b: Readability.RGB) -> Double {
        Readability.contrast(a.luminance, b.luminance)
    }

    private static func holds(_ colour: Readability.RGB, over grounds: [Readability.RGB], floor: Double) -> Bool {
        grounds.allSatisfy { contrast(colour, $0) >= floor + margin }
    }

    private static func largestFactor(where holds: (Double) -> Bool) -> Double {
        if holds(1) {
            return 1
        }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 48 {
            let mid = (low + high) / 2
            if holds(mid) {
                low = mid
            } else {
                high = mid
            }
        }
        return low
    }

    private static func smallestFactor(where holds: (Double) -> Bool) -> Double {
        if !holds(1) {
            return 1
        }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 48 {
            let mid = (low + high) / 2
            if holds(mid) {
                high = mid
            } else {
                low = mid
            }
        }
        return high
    }

    static func deepened(_ ink: Readability.RGB, over surfaces: [Readability.RGB], floor: Double) -> Readability.RGB {
        let factor = largestFactor { holds(ink.scaled(luminanceBy: $0), over: surfaces, floor: floor) }
        return factor >= 1 ? ink : ink.scaled(luminanceBy: factor)
    }

    static func dimmed(_ ink: Readability.RGB, to level: Double, over surfaces: [Readability.RGB],
                       floor: Double) -> Readability.RGB
    {
        let lowest = smallestFactor { holds(ink.scaled(luminanceBy: $0), over: surfaces, floor: floor) }
        return ink.scaled(luminanceBy: max(level, lowest))
    }

    static func calmed(_ base: Readability.RGB, by calm: Double, text pane: Readability.RGB,
                       letter: Readability.RGB) -> Readability.RGB
    {
        let lab = base.oklab
        let lightness = lab.L, chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        let hue = atan2(lab.b, lab.a)
        func shade(at lightness: Double) -> Readability.RGB {
            let wanted = chroma * (1 - calm)
            func make(_ c: Double) -> Readability.RGB {
                Readability.RGB(L: lightness, a: c * cos(hue), b: c * sin(hue))
            }
            func inGamut(_ c: Double) -> Bool {
                let l = pow(lightness + 0.3963377774 * c * cos(hue) + 0.2158037573 * c * sin(hue), 3)
                let m = pow(lightness - 0.1055613458 * c * cos(hue) - 0.0638541728 * c * sin(hue), 3)
                let s = pow(lightness - 0.0894841775 * c * cos(hue) - 1.2914855480 * c * sin(hue), 3)
                let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
                let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
                let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
                return [r, g, b].allSatisfy { $0 >= -1e-6 && $0 <= 1 + 1e-6 }
            }
            if inGamut(wanted) {
                return make(wanted)
            }
            var low = 0.0, high = wanted
            for _ in 0 ..< 40 {
                let mid = (low + high) / 2
                if inGamut(mid) {
                    low = mid
                } else {
                    high = mid
                }
            }
            return make(low)
        }
        func holdsAt(_ lightnessShare: Double) -> Bool {
            let candidate = shade(at: lightness * lightnessShare)
            return contrast(candidate, pane) >= orangeTextFloor + margin
                && contrast(letter, candidate) >= orangeTextFloor + margin
        }
        let share = largestFactor(where: holdsAt)
        return shade(at: lightness * share)
    }

    static func dimmedOrange(_ orange: Readability.RGB, to level: Double, text pane: Readability.RGB) -> Readability.RGB {
        func holdsAt(_ factor: Double) -> Bool {
            let candidate = orange.scaled(luminanceBy: factor)
            return contrast(candidate, pane) >= orangeTextFloor + margin
                && contrast(Palette.letter(on: candidate), candidate) >= orangeTextFloor + margin
        }
        let lowest = smallestFactor(where: holdsAt)
        return orange.scaled(luminanceBy: max(level, lowest))
    }
}

public enum Receding {
    public static let idleSeconds: TimeInterval = 20
    public static let inkContrast = 7.0
    public static let quietInkContrast = 4.5
    static let margin = 0.002

    public static func inks(of look: Palette.Steps) -> (ink: Readability.RGB, quietInk: Readability.RGB) {
        (receded(look.ink, on: look.pane, to: inkContrast), receded(look.quietInk, on: look.pane, to: quietInkContrast))
    }

    static func receded(_ ink: Readability.RGB, on pane: Readability.RGB, to ratio: Double) -> Readability.RGB {
        let target = ratio + margin
        guard Readability.contrast(ink.luminance, pane.luminance) > target, ink.luminance > 0 else { return ink }
        let wanted = ink.luminance > pane.luminance
            ? target * (pane.luminance + 0.05) - 0.05
            : (pane.luminance + 0.05) / target - 0.05
        return ink.scaled(luminanceBy: wanted / ink.luminance)
    }
}
