# Slice 0 findings

Empirical results from the probe. Machine: macOS 26 (Tahoe), single 3008x1692 display, an incumbent window manager running (relevant — see below). Update this file as more runs land.

## 1. The private-call bridge: GREEN

`probe list` bridged 15/15 AX windows to `CGWindowID`s, and every ID cross-checked against the window server's own list (`CGWindowListCopyWindowInfo`). All three target apps bridge cleanly: Brave, Ghostty, Proton Mail — plus Electron (Claude, Asana, Slack, Compass) and Catalyst (Messages, Music) apps.

Stronger still: the incumbent window manager's own enumeration reports the **exact same IDs** for every window. It uses the same single private call, so this validates our binding against a reference implementation. Finder showed one phantom AX window that did not bridge (no real window behind it) — harmless, but enumeration must tolerate it.

## 2. Parking: works, but macOS clamps it to a sliver — AMENDS THE DESIGN

Tested against a throwaway accessory-policy window (unmanaged by the incumbent), moved externally via the probe — the exact production path. No window manager interference:

| asked (Quartz)            | got          | meaning                                                |
| ------------------------- | ------------ | ------------------------------------------------------ |
| (3136, 1820) — fully off  | (2968, 1660) | pulled back: ~40px kept reachable, title bar on-screen |
| (3006, 1690) — 2px sliver | (3006, 1660) | x accepted as asked; y clamped so the title bar stays  |
| (300, 300) — restore      | (300, 300)   | exact round-trip, ID unchanged throughout              |

Control: the same window moving **itself** via `setFrameOrigin` (in-process, no AX) and asking for fully off-screen landed at the identical clamped spot. On macOS 26 the clamp is AppKit/window-server policy for every path, not an AX quirk — no one gets fully off-screen.

**Conclusion:** fully-off-screen parking ("beyond the union of all display bounds", per DESIGN.md) is not achievable through the external AX path — AppKit constrains the frame. The achievable floor is a **corner sliver: 1px wide, title-bar-height tall**. This is exactly where the incumbent parks hidden windows in production (observed: every hidden window at x=3007 on this 3008-wide display, y leaving a ~52px strip), so the strategy is battle-tested at the 1px floor. Park spec becomes: bottom-right corner sliver, per-display (the union's corner may lie on no display in L-shaped multi-monitor arrangements — pick a real display's corner so the sliver cannot peek onto another monitor).

**Amended 2026-12-28:** a real display's corner is not enough, because the rest of the window hangs past it. With a 1920x1080 monitor to the right of a 1512x982 laptop, windows parked from the laptop showed their top 128 pt on the monitor. The bottom-left corner takes the same 1px sliver through AX (asked (-699, 952) for a window 700 wide, got (-699, 950)), so the corner is chosen by where the whole window lands (`ParkingLot.parkPosition`).

Identity through parking is solid: the `CGWindowID` never changed while parked or after restore, matching the incumbent's operating assumption.

Caveat discovered on the way: windows currently _managed by the incumbent_ snap back to their enforced positions within ~50ms of any external move (tested on Music). Any park testing on this machine must use unmanaged windows until Lodestar takes over.

## 3. Tab-hidden windows vanish from live AX enumeration

The incumbent's cached model tracks 8 Ghostty windows; live `kAXWindows` polling sees only 3. The other five are native-tab-backgrounded windows — real windows, absent from both AX enumeration and the CG on-screen list. **Consequence:** the resolver cannot re-enumerate on demand; it must observe windows as they appear (AX notifications) and keep elements cached — the cached-model lesson, now with a second reason (the first being hung-app stalls).

A tempting fallback died on inspection: "check the CG all-windows list to tell hidden from closed." Tab-hidden live windows do appear there — but so can long-dead ones. Ghostty holds **71** layer-0 window records server-side, including windows closed during testing (12368, 12376 stayed listed after closing), while Brave releases closed windows immediately (113 vanished). Whether a dead window lingers is app-dependent, so CG-all presence is not a liveness signal. The only truthful discriminator between _closed_ and _hidden_ is a cached AX element plus `kAXUIElementDestroyed` notifications. That makes the cached model mandatory for three independent reasons: hung-app stalls, tab-hidden invisibility, and closed-vs-hidden ambiguity.

## 4. Close/reopen identity churn: CONFIRMED for all three targets — slice 0 complete

Run, one app at a time, and close/reopen windows while it watches (⌘⇧T in Brave; quit-and-relaunch too):

```sh
.build/debug/probe watch Brave --seconds 60
.build/debug/probe watch Ghostty --seconds 60
.build/debug/probe watch Proton --seconds 60
```

Expected on macOS: closed windows return with fresh IDs (`CHURNED`), meaning marks/breaths survive a close only via best-effort re-matching — which DESIGN.md already treats as the fallback. Record each verdict line here.

- Brave: **CHURNED** (2026-08-08) — the Default-profile window closed as id 113 and reopened as id 12342, verified by before/after enumeration diff. No ID reuse.
- Ghostty: **CHURNED** (2026-08-08) — a created-then-closed tab (12368) and a created-then-closed window (12376) each got fresh IDs and never returned; all persistent windows kept their IDs throughout. Tab-switching during the watch made the backgrounded window vanish from AX and return with the **same** id — that is a reveal, not a reopen: identity survives tab-backgrounding (as safe an anchor as parking), but only a cached element can address a window while it is hidden. (The v1 watch mislabeled reveals as `REUSED … after close/reopen`; fixed to `BACK`.)
- Proton Mail: **CHURNED** (2026-08-08) — quit-and-relaunch: window 3455 (pid 28973) became 12390 (pid 60208). Process death also cleared its old server-side records.

**Slice 0 verdict, overall:** the green-light shape from DESIGN.md holds. Live windows — parked, minimized, hidden, or tab-backgrounded — keep stable `CGWindowID`s for the whole session, so marks and breaths can pin them with confidence. A close is a hard identity break in every target app, so cross-close and cross-restart persistence is best-effort re-matching (relaunch the parent app, reposition), exactly the fallback the design already specifies. Nothing demotes to session-only. Amendments carried forward: sliver parking (finding 2) and the mandatory cached-model resolver (finding 3).

Two side-observations from the same diff. First, window-server IDs are practically monotonic within a login session (12325 → 12335 → 12342 across three consecutively created windows), so a dead mark's ID can never silently alias to a different window later — staleness is cleanly detectable, which is what lets marks trigger best-effort re-matching safely. Second, a freshly opened Ghostty window (12335) was tab-backgrounded and invisible to live AX enumeration from the start while the incumbent's cached model still tracked it — finding 3 reconfirmed on fresh data.

## 5. Build-night findings (prototype E2E, incumbent manager off)

- **A hyper-key shim rewrites events before the tap sees them.** Right ⌘ + key arrived as canonical `⌘⌃⌥⇧` (0x1e0000) with the device bit stripped — a shim transforms it upstream (identity unconfirmed: two candidate remapping tools run on this machine, and neither shows the transformation by name in its settings). Which tap sees raw vs. transformed flags depends on tap-chain insertion order and is not stable across process restarts. Consequence: the trigger accepts both the raw right-⌘ device bit (0x0010) and the canonical form, and shift-as-beside is only readable on trigger forms that don't already contain shift (raw device bit, or ⌘⌃⌥ "meh"). `hyper.shim-includes-shift` in the config documents which world you're in.
- **The shim also presses a real shift key** during transformed events, so sampling physical shift state (`CGEventSource.keyState`) cannot rescue beside-detection either — measured true exactly during event handling, false at idle.
- **Synthetic events posted at `.cgSessionEventTap` bypassed the shim** (posted at `.cghidEventTap` they got transformed). That ordering quirk is what let the E2E suite exercise raw-flag semantics, including beside, while the shim stays active for physical keys.
- **App minimum sizes break equal tiling**: Music refuses heights under ~600px, so a 3-way vertical split overflows its slice. Tiling is best-effort against app minimums; the model records the achieved frame, not the requested one.
- **Brave snaps to preferred widths** (2994 on a 3008 request) — cosmetic, same best-effort story.
- **Per-app `kAXFocusedWindowChanged` fires for non-frontmost apps too.** Treating it as global focus mis-focused breath restores; global focus must be gated on the app actually being frontmost (fixed in the model — the notification still tracks the window, which is how tab-reveals self-heal in).
- **The assign-on-free chain grammar makes exact paths instant, which is right for going but means a bound path can never be re-typed for delete/rebind** — the Delete gesture is unreachable for existing paths. v2 needs a distinct delete/rebind gesture; v1 workaround is editing `state.json`.
- Full E2E battery passed against real apps: summon/park-on-replace, 2- and 3-way beside splits, index jumps, orientation flip, searcher launch with async placement, Brave profile targeting by title suffix, mark bind/summon/dead-relaunch-rebind, breath save/restore/`B B` update, close-retile.

## 6. Adoption transients (2026-08-08, live probe of the user's session)

The classic tiling failure mode we're avoiding: transient windows entering the layout, and their exit leaving a crater. Empirical results on the live machine:

- **Accessory/system floaters can never be adopted — they can't even be tracked.** The model attaches AX observers only to `activationPolicy == .regular` apps. A live inventory found every floating overlay (Alcove notch windows, Control Center modules, a Superhuman sidebar sliver at 35×1075) owned by accessory/system processes on non-normal window layers (5, 24, 25, ~2^31). Two independent walls: process policy and window layer.
- **Untitled transients of regular apps get tracked but declined.** Observed twice in one hour, unprompted: Brave spawned `track id=16199 ''` and Finder `track id=16233 ''` — neither adopted (subrole/size/tab-coincidence filters). Tracking without adopting is correct: if one later proves to be a real window, focus self-heal still knows it.
- **Finder reveal (Brave's "show download" mechanic, `open -R`) has two paths.** With a suitable Finder window open, Finder REUSES it — an existing tracked window raises, no creation event, no adoption, layout untouched. With none, Finder creates one — adopted full-screen like any external open.
- **Adoption is a transaction: close restores what was displaced.** Each adoption records the members it displaced; when the adopted window is destroyed and its display's layout holds nothing else (the user never moved on), the displaced members return, retiled and raised. Verified live: YouTube fullscreen → reveal adopted Finder over it → ⌘W → `adopt-restore` put the video back, end state byte-identical to the start. Any layout activity after the adoption (summon, move, undo) cancels the restore — the world stays as the user last shaped it.
- Dialogs proper (`AXDialog`, palettes, popovers) are subrole-filtered. The known residual: document-browser windows (TextEdit's "Open") report `AXStandardWindow` and adopt — with restore-on-close, the cost of a wrong adoption is now one ⌘W.
- **Sweep respected dialogs only by luck — fixed.** `lode 0` parked every alive non-member window, which would have slivered a tracked `AXDialog` (password prompt, auth window) off-screen. Sweep now shares adoption's place-vs-event test (`Placement.isPlace`): dialogs, palettes, and popovers are never swept, never parked, never moved — they stay exactly where their app put them. Replace-parking was already safe (it parks displaced layout members only, and an event window is never a member).

## 7. AXEnhancedUserInterface animates AX window moves (2026-08-08)

The "summon slides up from the corner" report. When an assistive client (VoiceOver and similar AX tools) flips `AXEnhancedUserInterface` on an app, macOS ANIMATES that app's AX-driven frame changes — a parked window glides out of its bottom-right sliver instead of snapping. Measured on the live machine: Brave and Excel had the flag on (nothing else did); a park was 16 interpolated frames over ~220ms. "Sometimes" in the report = only flagged apps.

The fix, now load-bearing: `AXWindow`'s setters drop the flag for the duration of the mutation and restore it after, preserving assistive-tech semantics. Every frame mutation must funnel through `AXWindow` — `Parking` originally called `AX.set` directly and kept animating after the first fix. After routing: park and claim are each a single observed frame change. Residual macOS-owned animation we don't touch: the de-minimize genie for windows the user minimized themselves.

## 8. Chromium never reports window death — liveness must be asked, not awaited (2026-08-10)

The `lode b d` blank-window report. The model's only death signal was `kAXUIElementDestroyed`, and Chromium never delivers it: in a 3.5-hour session, 41 destroy notifications arrived (Finder, System Settings, Zoom, Console) and zero from Brave across dozens of window closes — 30 Brave records the model called alive were gone from the window server. A ghost titled `New Tab - Brave - Default` matched the profile summon, won `candidates.first` (dictionary order — the "inconsistently"), became the sole layout member (parking everything else), and every AX call on its dead element silently no-opped: Brave activated with nothing placed.

A controlled experiment (open a Brave window, cache its element, close it via its AX close button, interrogate the corpse) pinned the behavior:

- `AXObserverAddNotification(…, kAXUIElementDestroyed)` on the window element returns **success** — registration works; the notification simply never fires (waited 5s). There is nothing to await and nothing to log.
- The dead element answers `kAXRoleAttribute` with **`.invalidUIElement` (-25202)** — exact, and distinct from a hung app's `.cannotComplete` (-25204), which must keep reading as alive or a beachball becomes mass window-death. (`AX.copy` collapses all errors to nil, so verification reads the raw `AXError`.)
- The window-server all-list dropped the closed window within 3s, while a **minimized** window stays listed and stays `.success` — and tab-hidden/parked/other-Space windows stay listed too (§3), so list-absence is a sound death signal. Presence proves nothing: dead windows can linger server-side app-dependently (§3's Ghostty lingerers), so the list never resurrects.

The fix, two tiers funneling into one `bury` path (which fires `onDestroyed`, so layouts retile and parking forgets, same as a real destroy): `sweepAgainstWindowServer()` — one hang-immune CG call burying every alive record the server no longer lists — runs at every destination lookup, focus sync, `lode 0`, and breath save; `verify(id)` — the per-element role read where only `.invalidUIElement` kills — gates every verb that acts on a specific window (summons, marks, breaths, index jumps, history walks, `place` itself). Ghost accumulation is what made per-lookup verification cheap to keep cheap: the sweep buries the day's dead in one call, so element probes touch only windows the server still lists. Destination ties are no longer dictionary order: most recently focused wins, then newest id (§4 monotonicity).

## 9. Concurrent update applies destroy the install — one flight, ever (2026-08-13)

The first field auto-update: three presses of Check for Updates within 90 seconds spawned three full check→download→stage→apply pipelines in the same process (the old instance keeps running until a successor takes the pid file, so "apply started" never meant "done"). Each apply blindly cleared `lodestar.app.previous` before swapping — apply 2 deleted apply 1's rollback copy, apply 3 deleted the last surviving bundle and then found the install slot empty. The watchdogs compounded it: rollback was `rm -rf $APP; mv $PREVIOUS $APP` unconditionally, so a second watchdog could delete the app when `.previous` no longer existed to restore. End state: no bundle on disk, no process running.

- The check flag guarded only the network window; a staged/applying run offered no re-entry protection at all.
- The repeat presses were rational: the force path flashed once at apply and went silent, so "nothing happened" invited another press.
- Fixes, in the order they matter: a phase machine (`idle → checking → ready → applying`, applying terminal for the process — a repeated press joins the run and says so in a flash); swap preflight (install must exist, `.previous` must be absent — a lingering `.previous` means an unresolved story, stand down, never delete it); watchdog rollback gated on `[ -d "$PREVIOUS" ]` — deleting the app with nothing to put back is never the answer.
- Recovery lesson: the release pipeline's `dist/` holds the exact notarized bundle — reinstall is one `ditto -x -k` away.

## 10. What breaks if it is undone (2026-12-19)

Facts the code depends on and cannot show. Undoing any of these loses data, hangs, crashes or kills the app, leaks something private, drops a security check, or sends the person's input to the wrong place. One that a test can catch belongs in the test.

- **Event taps.** An active tap holds every keystroke on the Mac until its callback returns, and macOS disables one that overruns. The keyboard tap reaches main, so nothing on main or in a tap callback may take a contended lock, call AX without a short timeout, start audio, list audio devices, or read the pasteboard.
- **The main-thread watchdog.** Its clock stops while the Mac sleeps. On wall time, a lid closed in the middle of a ping aborts the app on wake.
- **Reads that never return.** cfprefsd and IORegistry reads can hang for good, so they run off main. A file on a dead mount can too, so the clipboard's file reads share a concurrent queue: on a serial one, no later copied file would be read.
- **Signals.** SIGUSR1 and SIGUSR2 are ignored before their dispatch sources are made. Their default action ends the process, and `lodestar reload` sends SIGUSR2.
- **The AX timeout.** A timeout set on the system-wide element becomes the whole process's timeout. Set it on the element it returns.
- **Swift exclusivity.** Vim's `visualLine` runs while `key` holds the shell's buffer `inout`, and the engine is held the same way during a keystroke. Read the buffer passed in, and write back on the next turn of main; otherwise the process aborts.
- **Stack sampling.** Between suspending main and resuming it, `StackSampler` may not allocate, log or look up a symbol: the suspended thread may hold that lock. The watchdog names symbols only after main has answered, for the same reason.
- **AVAudioEngine.** Two engines on one input bus crash in `installTapOnBus`, so a process has one `AudioInput`. Its change notice arrives on the engine's own queue, which waits, so the handler only hops to another. A discarded engine is kept for five minutes, because AVFAudio still sends property changes to it. An input node fixes its formats at first sight, so a new device or rate needs a new engine, and one built for the built-in mic beside a default headset fails, which is why `BridgeMic` uses an AudioQueue.
- **A wedged speech or audio call never returns,** cancelled or not. Only an abandoning deadline gets past it; a task group or a race waits for the loser.
- **MLX.** The allocator is not known to be safe against an evaluation on another thread, so clearing its cache goes through the lane that evaluations use.
- **Sealed journals.** Read another process's journal with `readOnlyReplay`. `open` repairs the tail, and would cut an append in flight.
- **The instance lock.** The holder's record is written into the locked file in place. Replacing the file makes a new inode, which is a different lock.
- **The keychain.** The rings live in the login keychain: the data-protection keychain refuses a Developer ID app that has no application identifier.
- **The pasteboard.** NSPasteboard crashes when read off its queue, and a read can wait for ever on a lazy provider, so a service reads it.
- **Quitting.** The main-thread watchdog stops before parked windows are restored; otherwise it aborts the restore and launchd relaunches the app.
- **Core ML.** Its outputs are autoreleased, so Parakeet decodes each window in its own pool. Without one, a caller that never suspends leaks them all.
- **Key effects.** An effect that posts ⌘V runs inside the keystroke that asked for it, while window moves wait a turn of main. Nothing orders a dispatched block against the next key, so a paste that waited could land after it.
- **Posted clicks.** The pointer is warped to the point, then given a moment, before the press. A move posted with the press arrives late and makes the click a drag.
- **Listing keyboards** only enumerates the HID manager. Opening it would ask the person for Input Monitoring.
- **Links.** No log line carries a URL, nor an error's `localizedDescription` from opening one, which can embed it: log its domain and code. People paste the log to others.
- **Downloaded updates.** A zip this process downloads has no quarantine flag, so Gatekeeper never assesses it. The two `codesign` checks before the swap are the only gate.
- **The update watchdog** is spawned detached, in a session of its own. launchd ends the rest of the job when the old build goes, and then nothing would put it back.
- **Releases.** A published release is immutable, so `ship.sh` uploads a draft and `verify-build.yml` starts it on the oldest macOS it claims before it is public. 0.37.0 ran on the Mac that built it and on nothing older.
- **The Homebrew cask.** `promote.yml` takes only a version from the site and downloads that tag's zip from GitHub, never from a URL the site supplied. `bump-cask.sh` hands git the token through the environment, because any process can read an argument.
- **Model deadlines.** A short, non-repeatable XPC method is shielded from its caller's cancellation, so the models service's slow methods are declared `.long`.
