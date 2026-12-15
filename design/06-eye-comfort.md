# 06 · Eye comfort

The one appearance setting. Through the evening Lodestar makes its own surfaces dimmer and calmer, dimmer still late at night, and a surface you leave alone grows quieter. It always follows the Mac's own look. On by default, one switch, and it never touches what you copy or view.

## What it is for

A screen is brightest when the room is darkest. Lodestar cannot dim the Mac, but it can stop its own panels from being the brightest thing in a dark room, and it can do so without being asked, the way a good lamp does. The claim is comfort, not sleep.

## Origin

- **Decided with Ceramic** (20 October 2026): one setting, named for its purpose, "Eye comfort", on by default with one off switch. **No switch since 0.57** (27 November 2026): on for everyone, always. The schedule follows the sun, because a fixed schedule is wrong half the year; receding is housed here because it is the same idea in space rather than time.
- **No night look at bedtime** (22 October 2026). The first draft took Lodestar's surfaces dark at bedtime even while the Mac was light. A dark room is the case for dark, and people work in dark rooms long before bedtime and sometimes never; Lodestar cannot see the room, and the Mac's appearance is the person's own answer (Auto takes every app dark together at sunset). A panel that turned dark on its own would be the odd one on a light screen and would break the rule that a surface follows the look the person chose. What the evidence supports is less light, so bedtime brings a deeper dim instead.
- **Brightness, not hue.** The Lighting Research Center's study of Night Shift found that brightness, not colour temperature, decides what evening light does. So Lodestar dims and never tints; colour temperature stays with Night Shift.
- **Dimming is luminance.** The prototype dimmed by 12% of perceptual lightness, which is about a 35% cut in luminance: clay turned grey, quiet ink fell under its floor, and the orange went brown to stay readable. The research's figures are luminance. Dimmed as luminance, clay stays clay.
- **Sleep Focus cannot be read.** macOS tells an authorised app only that a Focus is on, not its schedule, so bedtime is estimated from sunset.

## Values

### The schedule

| When                       | What Lodestar's own colours do                      |
| -------------------------- | --------------------------------------------------- |
| day                        | full                                                |
| sunset to one hour after   | ease to 96% of their luminance                      |
| one to three hours after   | ease to 88% of their luminance; the orange calms    |
| bedtime until sunrise      | ease to 80% of their luminance (the dark look's inks to 65%) |
| sunrise to two hours after | ease back to full                                   |

**Which colours dim:** the bright ones. In the light look, the surfaces (ground, pane, key, side); in the dark look, the ink, quiet ink and the clay slab. Every channel is scaled together in linear light, so hue and saturation are exactly unchanged.

**The dark look's inks dim deeper.** They follow the schedule on a steeper line: 93% at 96%, 79% at 88% and 65% at bedtime (`EyeComfort.dark`). In the light look the light comes from the surfaces, and dimming them past 80% makes the pane read as dirty grey beside other, undimmed windows for a negligible cut in light: melatonin suppression follows the log of illuminance (Zeitzer et al. 2000), so 80% is only 0.1 log unit. In the dark look the light comes from the text, and what dimming it buys is less halation, the glow around light text on dark, which matters most with astigmatism. At 65% body text on the pane is about 9.9 : 1, well above the 7 : 1 floor. Quiet ink stops at about 75% of its luminance, where it meets its 4.5 : 1 floor on the night's surfaces. The clay slab still dims by the schedule's own level: it carries the light look's dark inks, which are solved at that level, and dimmed deeper their quiet ink would fall to about 4.4 : 1 on it.

**In the evening, by day's look:** pane `#E9E2DB` at 88%, ink 13.7 : 1 and quiet ink 5.3 : 1. **At bedtime:** pane `#DFD9D2` at 80%, ink 12.5 : 1 and quiet ink 4.9 : 1. Clay cannot go much deeper: quiet ink reaches its floor near 72%.

**The orange calms:** its chroma falls by up to 10% at the same hue, and its lightness falls just enough to keep 4.5 : 1 as text on the dimmed pane. In the dark look it dims with the ink, but never below 4.5 : 1 as text, which it reaches by 88%.

**The sun** is computed from the Mac's time zone: the zone's own coordinates from the system's zone table, then the standard solar formulas. No location is asked for. Where the sun does not set or rise, sunrise is 07:00 and sunset 21:00.

**Bedtime** is four hours after sunset, held between 21:30 and 00:30, and lasts until sunrise.

**Steps.** The level is worked out every five minutes and on waking, a clock change or a time-zone change. Each step is under 1% of the current level, so none is seen: bedtime's deeper dim eases in over 90 minutes, and the morning's climb is geometric so its middle does not step.

**Quiet ink at bedtime.** In the light look, quiet ink deepens a shade at 80% (`#61534A`) so it holds 4.5 : 1 on the well and the ground as well as the pane.

### Receding

The pill and the meeting's chip stay on screen while the work is elsewhere. After 20 seconds without attention their ink moves toward their pane, to 7 : 1, and their quiet ink to 4.5 : 1, so the two keep a visible order (at 5.5 and 4.5 they read as one grey: contrast bunches near the floor). Receding is off while Increase Contrast is on. They come back at once on hover, a key, a change of state, or when the meeting is due. A lit key never recedes.

### Not a setting

Until 0.57 it had a switch in Settings, General, and the config key `appearance.eye-comfort`. Since 0.57 it is how Lodestar looks: easing the eyes is health, and DESIGN.md's appearance sentence leaves health to the product. A file that still names the key loads clean, and the next write drops it.

## Rules

1. **Never tints.** Lightness moves; hue and saturation do not.
2. **Never touches content.** Images, swatches, previews and app icons are drawn as they are at every hour.
3. **The floors hold at every hour.** Ink 7 : 1, quiet ink and the orange as text 4.5 : 1, a lit fill 3 : 1, at every point of the schedule and while receded.
4. **No visible step.** Every change is too small to see.
5. **The Mac chooses the look.** Lodestar never changes between light and dark on its own; Eye comfort only dims within the look the Mac is in.
6. **Off is exactly off.** With the switch off, Lodestar is at full level and nothing recedes.

## Enforcement

- Pure tests in Core: sun times against almanac values for several cities and the polar fallback; bedtime's clamp; the level at every minute of a day; hue and saturation unchanged; every floor at every level, by day and by night.
- App tests: the theme reads the level from one place; Lodestar never leaves the Mac's look; receding moves the pill's and the chip's ink to their floors and back at once; off leaves everything at full.
- The colour sheet renders at evening and bedtime as well as at full.

## Renders

`foundation-colour` at full, evening and bedtime, in both looks; the launcher, Settings, Keep and the pill at evening and bedtime; the pill and the chip receded.

## Status

Built 22 October 2026. Measured: light look at 88%, pane `#E9E2DB`, ink 13.7, quiet ink 5.3, orange `#BC3406` at 4.51; at 80%, pane `#DFD9D2`, ink 12.5, quiet ink 5.2, orange `#B13106` at 4.51. Dark look at 80%: ink 12.0, quiet ink 5.5, orange `#E54E14` at 4.51. Since 15 December 2026 the dark look's inks go to 65% at bedtime: ink 9.9, quiet ink 5.3, orange `#E54E14` at 4.51. The level lives in one place; because AppKit offers no appearance pass while the look stays the same, a level step asks the surfaces with baked colours to repaint, only when the level changes. The app icon keeps the full brand orange.

## Prototype lessons

- **Dim luminance, not lightness.** The prototype's grey clay and brown orange came from dimming perceptual lightness by 12%.
- **Receded inks converged.** Moving both inks toward the pane made ink and quiet ink nearly the same grey; they now recede to different floors.
- **Repaint from one place.** The prototype called every view's appearance callback on each level change; the level should live where the palette is resolved, so a surface repaints the way it does for a look change.

## Decided in review

- No night look at bedtime; a deeper dim (80%) instead, and the Mac's appearance always chooses light or dark (22 October 2026).
- In the dark look the ink dims too, to 80% of its luminance at bedtime (about 12 : 1, quiet ink 5.5 : 1). The orange dims with it only as far as 4.5 : 1 as text allows.
- The dark look's inks go deeper, to 65% at bedtime (about 9.9 : 1, quiet ink 5.3 : 1), while the light look stays at 80% (15 December 2026). Light text on dark is where the glow is, and the light look's surfaces turn grey past 80% for almost no cut in light (above).
- The meeting's quiet chip is the one surface a key does not wake (24 October 2026): the hand may be typing in the meeting, and a flash to full ink at every keystroke would be the chip asking again. A hover still brings it back, and it recedes after 20 seconds (design/15-meeting-stub.md).

## Later

- **The room's own light.** The Mac's ambient light sensor would tell Lodestar how dark the room actually is, which the sun only estimates. macOS offers no public way to read it; worth exploring if that changes.
