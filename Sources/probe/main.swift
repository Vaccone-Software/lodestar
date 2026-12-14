import AppKit
import LodestarWindows

// AX calls block on a hung app unless a timeout is set.
setGlobalAXTimeout(1.0)

var arguments = Array(CommandLine.arguments.dropFirst())

func usage() -> Never {
    print("""
    probe — lodestar slice 0: is a CGWindowID a handle we can build breaths on?

    usage:
      probe check [--prompt]           accessibility trust + window-server reach
      probe smoke [--seconds N] [--ceiling-ms N]  post inert events through the live taps, time them
      probe pointer [--seconds N]      which fields name the device on each pointer event (reads only)
      probe listening devices|tap|clamp  headphone safety: outputs and curves, a process tap
                                       (--noise DBFS, --nudge), a volume ceiling (--presses N,
                                       --virtual or --swallow)
      probe border [--seconds N] [--level normal|floating] [--settle-ms N] [--radius R]
                                       an outline on the focused window: stacking checked, hidden while it moves
      probe displays                   display bounds, their union, the parking point
      probe cg [--all]                 raw window-server list (works without accessibility)
      probe list                       every app's windows with CGWindowIDs (the private-call bridge)
      probe park <wid> [--seconds N] [--sliver]
      probe park --app <name> ...      park a window beyond all displays, then restore it
      probe move <wid> <x> <y> [<w> <h>]
                                       set a frame (size, position, size again)
      probe watch <app> [--seconds N]  log window ids while you close/reopen windows
      probe selection [--write]        which apps expose character geometry and a settable
                                       selection, the two facts a selection mode needs
      probe pressables <app>           the click door's harvest measured: the batched walk's node
                                       count and time, and which elements press outside its role list
      probe selectsense <app> [--units]
                                       select's bench: capture a window by id, read it with both
                                       recognition passes, type every visible word through the
                                       auto-anchoring grammar and report where uniqueness landed
      probe editor survey [--app A]    every editable field: readable, settable, word rects, attributes
      probe editor field <app> [--find T] [--write] [--undo] [--notify] [--long] [--image P]
                                       one field: word rects checked against OCR, a one-word fix,
                                       ⌘Z, change notifications; writes only with --write, restores
      probe speech [--seconds N] [--words a,b] [--dictation] [--cycle] [--auth]
                                       the draft's questions: latency to first word, revisions,
                                       restart cost, contextual vocabulary, which TCC grant
      probe update-feed          one real update check on each channel, nothing applied
      probe memory-seed [--events N] [--legacy]
                                       what the prewarmer's boot seed holds, from a synthetic
                                       sealed logbook of its own: baseline and peak footprint
      probe memory-rollup [--events N] [--legacy]
                                       the same for the monthly roll (thirteen months, both logs)
      probe memory-coach [--events N]  the same for the coach's refresh (ninety days of whole events)

      copy --pid-file P [--lock L] [--quit-seconds N] [--wait N] [--ignore-term] [--spawn-child]
                                       a stand-in for a running Lodestar: takes over as the app does (with
                                       --lock, holding the instance lock; without, by the pid file, as an
                                       older build did), says BOOT/TOOK/READY/TERMED/EXITING, and ends on
                                       SIGTERM (for the tests)
      stranger --signal-log F          an unrelated process that writes down every signal it is sent

    the slice-0 questions, and the command that answers each:
      1. does _AXUIElementGetWindow bridge AX windows to real window-server ids?  -> list
      2. does off-screen parking hold, and does the id survive it?                -> park
      3. do ids survive close-and-reopen? (Brave, Ghostty, Proton Mail)           -> watch
    """)
    exit(2)
}

guard !arguments.isEmpty else { usage() }
let command = arguments.removeFirst()

switch command {
case "check": runCheck(&arguments)
case "displays": runDisplays(&arguments)
case "cg": runCG(&arguments)
case "list": runList(&arguments)
case "park": runPark(&arguments)
case "move": runMove(&arguments)
case "watch": runWatch(&arguments)
case "selection": runSelection(&arguments)
case "harvest": runHarvest(&arguments)
case "termtext": runTermtext(&arguments)
case "selectpipe": runSelectPipe(&arguments)
case "selectsense": runSelectSense(&arguments)
case "pressables": runPressables(&arguments)
case "tabs": runTabs(&arguments)
case "badges": runBadges(&arguments)
case "find": runFind(&arguments)
case "press": runPress(&arguments)
case "key": runKey(&arguments)
case "owners": runOwners(&arguments)
case "border": MainActor.assumeIsolated { runBorder(&arguments) }
case "ocrlive": runOCRLive(&arguments)
case "speech": runSpeech(&arguments)
case "dictation": runDictation(&arguments)
case "editor": runEditor(&arguments)
case "smoke": runSmoke(&arguments)
case "pointer": runPointer(&arguments)
case "listening": runListening(&arguments)
case "memory-seed": runMemory(&arguments, rollup: false)
case "update-feed": runUpdateFeed()
case "memory-rollup": runMemory(&arguments, rollup: true)
case "memory-coach": runMemory(&arguments, rollup: false, coach: true)
case "memory-prepare": runMemoryPrepare(&arguments)
case "copy": runCopy(&arguments)
case "stranger": runStranger(&arguments)
case "help", "--help", "-h": usage()
default:
    fputs("probe: unknown command '\(command)'\n\n", stderr)
    usage()
}
