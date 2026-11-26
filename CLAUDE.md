# CLAUDE.md

Menu-bar utility for **Prism-launched Minecraft** and **Roblox** on macOS. AppKit only, no
dependencies, no Xcode project. Read `docs/ARCHITECTURE.md` before changing structure
and `docs/PERFORMANCE_BUDGET.md` before changing anything that samples, paints or scans.

## Commands

```bash
bash scripts/test.sh     # assert harness in Tests/CoreTests (91 checks); exit 0 = all pass
bash scripts/build-app.sh # release build → dist/GameMode.app (arm64, ad-hoc, LSUIElement)
open dist/GameMode.app    # LaunchServices launch
```

`scripts/*.sh` have no exec bit in this checkout — always run them with `bash`.

`scripts/test.sh` builds only `GameModeCore` and `CoreTests`; it does **not** compile the app
target. Run `bash scripts/build-app.sh` after touching `Sources/GameModeApp/` to compile it.

The app has four diagnostic flags (they exist for measurement, not for users):

```bash
dist/GameMode.app/Contents/MacOS/GameMode --print-launch-ms   # exec → status item ready
dist/GameMode.app/Contents/MacOS/GameMode --probe-once        # one probe, print, exit
dist/GameMode.app/Contents/MacOS/GameMode --tcp               # force the TCP-connect path
dist/GameMode.app/Contents/MacOS/GameMode --dump-menu         # one probe + menu-open path, print rows, exit
```

`--dump-menu` prints before the asynchronous two-pose report lands, so the game rows read
`checking…`. Set `GAMEMODE_DUMP_SETTLE_MS=<ms>` to let the report land first — that is how the live
level 1/2/3 evidence was read:

```bash
GAMEMODE_DUMP_SETTLE_MS=2200 dist/GameMode.app/Contents/MacOS/GameMode --dump-menu
```

This is the dependable read-back on this host. Accessibility grants are keyed per binary and every
ad-hoc rebuild changes the CDHash, so a freshly compiled AX reader gets an empty tree; `--dump-menu`
runs the same `menuWillOpen` → report → level-3 path inside the app and needs no TCC grant.

Settings live in `UserDefaults` under `local.gamemode` (`gamingMode`, `networkEnabled`,
`target`, `interval`, `neverSuggest`).

## Rules

- **Nothing polls while idle.** No timer, dispatch source, run-loop source or process scan
  exists unless Gaming Mode is on; process sampling runs only while the menu is open. A change
  that wakes the process when Gaming Mode is off fails the M1/M4 gate.
- **`GameModeCore` may not import AppKit.** Testable logic lives there; `GameModeApp` is wiring.
- **Tests first.** Every production change needs a failing check in `Tests/CoreTests/main.swift`
  first. No skipped checks, no loosened assertions, no suppressions.
- **Never signal a game.** `QuitPolicy` refuses a detected game pid before any other rule; the
  background-app list excludes it too. There is no `SIGKILL` path anywhere.
- **Only level 3 says "playing".** Launcher running / game JVM started / world loaded are
  distinct evidence levels (`ARCHITECTURE.md` §4).
- **No FPS claim, no swap figure, no "RAM used %".** Pressure level only.
- Numbers in docs come from a measured run with its protocol (`MEASUREMENTS.md`), never estimated.

## Tooling notes

- `swift test`/Swift Testing is not used: its macro plugin failed in 5 of 11 runs on this
  Command Line Tools-only toolchain. `scripts/test.sh` runs the assert harness instead.
- Screenshots are impossible on this host (no Screen Recording permission). The menu is read back
  through `--dump-menu` + `GAMEMODE_DUMP_SETTLE_MS` (see above). The Accessibility tree
  (`spikes/status_click`) worked earlier but loses its grant on every recompile.
- `spikes/` is development-only evidence and tooling; it is not part of `dist/GameMode.app`.
