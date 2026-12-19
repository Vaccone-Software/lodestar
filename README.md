# Lodestar

**Everything one key away**

Free tools that stay on your Mac: Write, Switch, Keep and Speak.
[lodestar.vaccone.software](https://lodestar.vaccone.software)

<!-- TODO: demo GIF. Ten seconds of one door working. -->

- **Write**: spelling and grammar checked as you type, in every app. A thin
  line under what reads wrong, fixed with a click, or with `lode ⇥` and a
  letter. Checked on your Mac.
- **Switch**: `lode space` opens any app, filling the screen, and `lode S` goes
  straight to Slack once S is its letter. Breaths (`lode ' W`) bring back whole
  layouts, relaunching what is not running.
- **Keep**: everything you copy, on `⇧⌘V`. A letter pastes, `/` searches, and a
  clip that is a color, a time or a measurement arrives read.
- **Speak**: `lode .` opens the draft. Talk and type into one cursor, edit as in
  any Mac text field or with Vim keys if you choose them, and `⏎` puts it where
  your cursor was. Turned into text on this Mac, and no audio is kept.

The first launch asks which one you came for and walks you through it. The
rest arrive later, one lesson at a time, when they would help.

Underneath all four is one grammar on one key. Lode is your right ⌘: hold it,
press a letter, and you are there. The same key reaches click hints
(`lode ;`), scroll mode (``lode ` ``), menu search (`lode -`) and Ask
(`lode ⏎`), which routes each web destination to the right browser profile.
Learn it once and your hands know it everywhere. SIP stays on. Spaces stay
untouched. One private API call, [documented](FINDINGS.md).

## Install

Requires a Mac with Apple silicon and macOS 27 or later.

[Download it from the website](https://lodestar.vaccone.software), or with
Homebrew:

```sh
brew install --cask vaccone-software/tap/lodestar
```

Lodestar asks for one permission, Accessibility, and continues the moment the
grant lands. Lode is right ⌘ by default, which means right ⌘ stops being a
command key. That is the trade, and it is configurable.

From source:

```sh
git clone https://github.com/Vaccone-Software/lodestar.git && cd lodestar
./scripts/install-app.sh
```

## Learn it

- Hold **lode** alone: the system teaches its own map.
- **`lode ?`**: the cheat sheet. Every gesture, your live graph and breaths,
  generated from your actual config.
- [GUIDE.md](GUIDE.md): the complete reference.
- [DESIGN.md](DESIGN.md): the philosophy. Every feature must become a fixed
  gesture the hand owns, or it is cut.
- [FINDINGS.md](FINDINGS.md): the engineering ledger. Every platform
  assumption probed, with verdicts.

Your config is one sparse JSON file: it holds only what you changed, the
schema documents every option with editor completion, and every write is
validated against your machine with ground truth (`lodestar check`,
`lodestar config set`). Agents and tools get a stable contract:
[AGENTS.md](AGENTS.md).

## Governance

Lodestar is an opinionated instrument, built and maintained by one person at
Vaccone. The design carries deliberate opinions, and the reasoning usually
exists in [DESIGN.md](DESIGN.md) or [FINDINGS.md](FINDINGS.md) before a
decision looks wrong. Issues are very welcome: start them with `lodestar
diagnose` output so they begin with evidence, and keep them respectful and
succinct.

## Development

```sh
swift build && ./scripts/test.sh   # the whole suite, sharded, about 20 s
./scripts/format.sh                # SwiftFormat, default rules (brew install swiftformat)
```

The gesture grammar, layout engine, and state stores are pure and tested in
`LodestarCore`. The app target is a thin AppKit shell. Once installed,
`lodestar diagnose`, `reload`, `reset-config`, and friends work from any
shell.

A skipped test fails the run unless `Tests/allowed-skips.txt` names it, because
a precondition that quietly went missing turns a test into a pass that tested
nothing. A line is `<where> <Class>.<test>` (or `<Class>.*`), where `any` is
everywhere, `ci` only on CI (the desk must run it), `desk` only off CI, and
`vm` only in `scripts/vm-test.sh`'s virtual Mac, added once a run there has
shown the skip. A hosted runner has no GPU and no Accessibility, and neither it
nor the virtual Mac reads text with Vision's accurate model. The `ci` rules
under the timing lane are about real time, which a shared runner cannot give.
A flaky test is parked in `Tests/quarantine.txt`, whose rules
`scripts/test-results.py --help` prints.

`scripts/desk-lanes.sh all` runs what CI cannot: the Thread Sanitizer, coverage
and the live tests. It takes the screen, plays sound and holds several cores
for about half an hour. `scripts/com.vaccone.lodestar.desk-lanes.plist` is a
template for running it weekly, and nothing installs it: copy it to
`~/Library/LaunchAgents`, replace each `/Users/YOU` (launchd expands neither
`~` nor `$HOME`), make the log folder it names, and load it. launchd does not
wake a sleeping Mac, and its jobs have no Accessibility, so the live tests that
need it report "not run".

### The mark

The mark is defined once, in `Sources/LodestarCore/Mark.swift`, and every
copy is drawn from it: the menu bar at runtime, and the app icon, the disk
image and the website's assets by script. Its color is a parameter.

```sh
./scripts/make-icon.sh                     # International Orange, into .build/mark/
./scripts/make-icon.sh --accent '#0A84FF'  # any color, by hex
./scripts/make-icon.sh --preset green      # a named color (Mark.presets)
./scripts/make-icon.sh --all               # every preset, one folder each
./scripts/make-icon.sh --install           # the shipped color, into packaging/
                                           # and the site checkout
```

Each run writes the `.icns` and its iconset, a 1024 preview, the favicon
(`icon.svg`), the bare mark (`mark.svg`) and the faces with their fills
(`mark.json`). Changing the mark means changing `Mark.swift`; `MarkTests`
pins it so that is a decision, not an accident. DESIGN.md, "The mark", has
the reasoning.

### Shipping

```sh
./scripts/ship.sh notes/v0.9.1.md --check   # the preflight alone, in seconds
./scripts/ship.sh notes/v0.9.1.md           # preflight, then the whole ship
./scripts/ci-status.sh [sha]                # CI on a commit; red: since when main is
```

A ship is an hour of building, notarizing and waiting, so everything that
would stop it is asked first, and every ✕ comes with the command that
fixes it: main with a clean tracked tree, notes named for `Version.swift`'s
version and committed, no tag or release of that version yet, local main
not behind origin, CI green on HEAD and on main (a red main blocks, whoever
broke it), Stoic pinned to a version tag, the notary profile and signing
certificate, gh allowed to push. A loaded Mac only warns, because the
smoke's 250 ms p99 fails on one.

## License

[FSL 1.1 with an MIT future grant](LICENSE.md). Fair Source: read it, audit
it, modify it for yourself. Do not ship a competing substitute. Each release
becomes MIT two years after it ships.
