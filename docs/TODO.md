# TODO.md

Ordered work. Each milestone ends with its gate in `PERFORMANCE_BUDGET.md` §5. Do not start a
milestone whose predecessor's gate has not been measured. Nothing starts until the plan is
approved.

Legend: `[T]` test written first and watched failing · `[B]` build · `[V]` verify · `[D]` doc

## M0 — Verification spike — DONE

- [x] `[B]` probes for ICMP, kqueue, argv, `rusage`, and a minimal measurement app
- [x] `[V]` **S1** unprivileged `SOCK_DGRAM` ICMP from unsigned, hardened-runtime, and `.app`
      configurations → works; `SOCK_RAW` refused; **`recv` includes the 20 B IPv4 header**
- [x] `[V]` **S1b** kqueue masks → `NOTE_FORK|NOTE_EXIT` register, `+NOTE_TRACK` = `ENOTSUP`,
      `NOTE_FORK` `data=0`
- [x] `[V]` **S3** `proc_pid_rusage` on a live Prism-shaped JVM; tick conversion matches `ps`
- [x] `[V]` **S4** live JVM argv read unprivileged, `argc=9`, instance id with a space,
      `EntryPoint` last, dock name `"Prism Launcher (Cracked): …"`
- [x] `[V]` **S5** pressure sysctl readable (2,2,2,2,1 over 90 s; swap flat throughout)
- [x] `[V]` **S6** footprint 12.6–13.9 MB; menu open 20–21 MB; startup 110–138 ms warm
- [x] `[D]` `SPIKE.md` written; spike code quarantined in `spikes/` (delete before shipping)
- [x] `[V]` **S2** `swift test` with Swift Testing on Command Line Tools only — **works**:
      2 tests passed, exit 0, no Xcode (`SPIKE.md` §8)
- [x] `[D]` S2 recorded; runner is plain `swift test`

## M1 — Skeleton and status item — DONE (`MEASUREMENTS.md`)

- [x] `[T]` `Settings.defaultGamingModeIsOff`
- [x] `[T]` `Settings.gamingModePersistsAcrossInstances`
- [x] `[T]` `Settings.gamingModeCanBeTurnedOffAgain` (strengthened: asserts the on state too, so a
      no-op setter cannot pass)
- [x] `[T]` `StatusPresentation.symbolName` off/on (`gamecontroller` / `gamecontroller.fill`)
- [x] `[T]` `StatusPresentation.accessibilityLabel` off/on
- [x] `[B]` `main.swift`, `AppDelegate`, icon-only status item, template SF Symbol
- [x] `[B]` menu: Gaming Mode (persisted), Refresh (disabled until M2), Quit
- [x] `[B]` `scripts/build-app.sh` → `dist/GameMode.app`, `Info.plist` (`LSUIElement`), arm64, ad-hoc
- [x] `[B]` `scripts/test.sh` + `Tests/CoreTests` — assert harness; swift-testing dropped after its
      macro plugin failed 5 of 11 invocations
- [x] `[V]` gate: idle **12.00 MB** · **0.00 %** CPU · **0 timers** · warm startup **132 ms**
- [x] `[V]` LaunchServices launch, 1 process, `LSUIElement=true`, clean quit
- [x] **deferred to their consuming milestones:** `SystemCPUTicks` (M3), `MonitoringPlan` (M2),
      `StatusTitle`/`TitleGate` (M2) — all delivered there

## M2 — Latency — DONE (`MEASUREMENTS.md`)

- [x] `[T]` `ICMPChecksum.compute` — known vector (RFC 1071 `0x220d`), odd length, zero payload
- [x] `[T]` `EchoReply` — IPv4 header present/absent, wrong type, wrong seq, truncated,
      oversized payload, empty
- [x] `[T]` `LatencyWindow` — min/avg/max, 1 of 20 = 5 % loss, timeout excluded from average,
      empty ≠ `0 ms`, capacity 20
- [x] `[T]` `TargetResolvePolicy` — resolve once, reuse within TTL, re-resolve at TTL,
      invalidate after 3 consecutive failures, success clears them
- [x] `[T]` mode label — `"TCP connect"`, never `"ping"` for TCP
- [x] `[T]` `MonitoringPlan` — off runs nothing, armed probes only, no network means no timer,
      menu open adds detail
- [x] `[T]` `TitleGate` / title text / accessibility — first paint, change + floor, no repaint
      while the menu is open
- [x] `[T]` `Settings` — network on by default, target/cadence validation and persistence
- [x] `[B]` `ICMPProbe` (skip IPv4 header, id 0, seq check, `poll` 1 s, cached address)
- [x] `[B]` ring buffer (20) + loss + error states
- [x] `[B]` status title behind `TitleGate` — **30 s** floor (15 s measured 0.21 %, cut ladder
      rung 1), no repaint while the menu is open, fixed 74 pt width
- [x] `[B]` target editor (`NSAlert` + `NSTextField`) and cadence submenu (1/2/5/10/30 s)
- [x] `[T]` `ProbeFailure` — `.timeout` / `.unresolved` / `.socket(errno)` / `.badReply` stay
      distinct, the window keeps the newest reason, and the menu names each one
- [x] `[B]` failure reasons wired through the socket, `poll` timeout and reply validation
- [x] `[B]` latency monitoring **off by default**, 5 s default cadence (user's direction: one
      host's RTT says nothing about a game server's location)
- [x] `[B]` TCP fallback on `EPERM`/`EACCES` — verified by forcing the path (`--tcp`): 49.09 ms,
      1 s timeout when unreachable, labelled "TCP connect"
- [x] `[V]` gate: 1.9 ms vs `/sbin/ping` (interleaved medians) · armed **13.33 MB** / **0.10 %** ·
      never `0 ms`

## M3 — Monitoring on demand — DONE, one check open (`MEASUREMENTS.md`)

- [x] `[T]` `ProcUsage.ticksToSeconds` + `cpuPercent` + `CPULoad.percent` — tick conversion,
      zero elapsed, pid reuse, whole-machine share
- [x] `[T]` `MenuReport.make` — evidence level, game/self exclusion, per-app CPU from two poses,
      system facts, Roblox row
- [ ] `[V]` per-app CPU vs `ps` ±20 % — **open**: attempted with Firefox under load on 2026-11-26,
      but Firefox's CPU sits in a content process and both numbers read the coordinator pid
      (3.3–4.3 % vs 2–8 %). Needs a single-process regular app; none installed (`MEASUREMENTS.md`)
- [x] `[T]` `HiddenApps.forgetAll` + `Reset hidden apps` row — the persisted `neverSuggest` list had
      no in-app way back (check `hiddenAppsCanBeForgotten`, suite 91; row verified hidden/visible)
- [x] `[B]` `Refresh now` → `Re-probe latency` — the old label promised a menu refresh that cannot
      happen because pressing a row closes the menu; the action was already correct
- [x] `[B]` `--dump-menu` prints `submenu:` instead of calling every submenu "cadences"
- [x] `[T]` level-3: `<instance>/minecraft/logs/latest.log` (and `.minecraft/`), markers read in
      order, whole session streamed, freshness against the JVM start
- [x] `[V]` level-3 against real session bytes — join → playing, leave → started, stale → started
      (2026-11-24 log, `spikes/bin/worldload_probe`)
- [x] `[V]` all 68 past gzipped session logs scanned with the shipped scan; markers counted per
      session, verdicts cross-checked with an independent awk pass, in-world time measured
- [x] `[T]` reload / dimension-change stop/start pair is not a world unload (554 of 761 stops;
      552 adjacent, 2 interleaved; four-line bounded lookahead)
- [x] `[V]` level-3 in a **live** session — 2026-11-26: in world → `Minecraft playing · Fabulously
      Optimized`; back at title → `Minecraft started`; game quit with Prism open → `Prism Launcher
      running — no game JVM`; Prism quit → `Minecraft — not running` (`MEASUREMENTS.md`)
- [x] `[V]` Roblox row live — 2026-11-26, player at Home: `Roblox running`, never "playing"
- [x] `[T]` `Pressure.from` — 1/2/4, unknown, nil
- [x] `[T]` `Thermal.label` — four states, "macOS reports" wording
- [x] `[T]` `PrismLaunchArgs.parse` — `"Prism Launcher (Cracked): …"`, quoted and unquoted,
      spaces in id, missing `-Xdock:name`, Additional Instance Dirs, `JavaCheck`/vanilla rejected
- [x] `[T]` `GameClassifier.classify` — Roblox player / `UnzippedBundle` / Studio / installer /
      MenuBar helper / Prism `EntryPoint` / vanilla main class / 2 JVMs (busiest + count)
- [x] `[T]` `DetectedGame.evidence` — launcher running / game JVM started / world loaded; only the
      last reads "playing"; a stale log is rejected; `Loaded 31 mods` is not a world
- [x] `[T]` `BackgroundApps.select` — regular apps only, excludes game and self, sort, top 5,
      hidden filtering
- [x] `[B]` `SystemProbe` — CPU ticks, pressure, thermal, process scan, argv read only for `java`
- [x] `[B]` two-pose sampling while the menu is open, cancelled on close, on its own queue so it
      cannot starve probes
- [x] `[B]` menu sections: CPU, pressure, thermal, detected game(s), heavy apps + reasons
- [x] `[B]` helpers excluded from the app list (`activationPolicy == .regular`)
- [x] `[V]` gate: menu peak **21.81–22.23 MB** (latency off) / **22.59–22.79 MB** (on) ≤ 26 MB ·
      no FPS claims · no swap figure

## M4 — Gaming Mode and quitting — DONE, one recorded gate miss (`MEASUREMENTS.md`)

- [x] `[T]` `GamingMode.transition` — off→scanning→armed, cancel on disable, double-enable no-op,
      result discarded if disabled mid-scan
- [x] `[T]` `QuitPolicy` — background apps only, confirmation required, `terminate()` vs
      `SIGTERM`, never `SIGKILL`, refusal surfaces after 5 s
- [x] `[T]` `QuitPolicy.rejectsGamePid` — a detected game can never be a quit target
- [x] `[T]` `HiddenApps` — session vs persisted, persistence across relaunch
- [x] `[T]` `MenuReport.minecraftTitle` — instance name for a game JVM, Rosetta note only when
      translated; `QuitWatch.stillRunningText` names the app and never claims a force
- [x] `[B]` enable/disable wiring + one-shot scan on enable (and on a persisted on at launch)
- [x] `[B]` exit watch (one check after 5 s), confirm dialog naming app + measurement,
      hide / never-suggest, Refresh now
- [x] `[V]` `terminate()` raises no Automation prompt (measured in M5: empty TextEdit quit in
      ~200 ms, twice, with no grant)
- [x] `[V]` gate: **100 cycles +1.02 MB** (≤ 2 MB) · armed 12.38–12.69 MB · off **11.99 MB /
      0.00 %**; **disable after menu use 20–21 MB, not ≤ 14 MB** — AppKit menu retention, recorded
- [ ] `[V]` wakeups: needs Activity Monitor or root; recorded as unmeasured, with the 0.00 % CPU
      consequence and `MonitoringPlan.timerCount == 0` instead

## M5 — Finish — DONE except what needs a live game or 8 h (`MEASUREMENTS.md`)

- [x] `[T]` `StatusPresentation.symbolName(forGamingMode:warning:)` — alert icon only when armed
      and the last probe failed; off never warns
- [x] `[B]` three cached template SF Symbols (idle, armed, alert), no animation, no 16/32 px
      bitmaps needed (SF Symbols are vector template images)
- [x] `[D]` `README.md` — behaviour, evidence levels, menu, build/install, measured numbers,
      limitations, non-goals
- [x] `[D]` `CLAUDE.md` — commands, diagnostic flags, "no polling when idle", never-signal-a-game
- [x] `[D]` `MEASUREMENTS.md` — M4 and M5, 3 runs per state, protocol stated (60 s settle + 60 s
      window, shorter than the 5 min the budget document asks for)
- [x] `[V]` `terminate()` vs Automation — **no prompt needed**: empty TextEdit quit ~200 ms after
      `terminate()`, twice, with no Automation grant. Also measured: `isTerminated` lags, so the
      exit watch uses `kill(pid, 0)` (a false "still running" alert was fixed before shipping)
- [x] `[V]` cycles: 100 open/close adds +1.02 MB
- [ ] `[V]` manual scenarios needing a live game or a loaded app: Minecraft playing · Roblox
      playing · Studio open · Chrome heavy · high pressure · quit refused — fixtures/unit tests
      only, listed as not run
- [ ] `[V]` 8 h soak: **not run**; the 3 × 120 s runs and the 100-cycle pass are the evidence there
- [x] `[V]` final release build, `lipo -archs` = `arm64`, signature valid; sanity run on the final
      binary
- [x] `[V]` `spikes/` is not part of `dist/GameMode.app`; kept in the tree as development evidence
      (the plan said delete before shipping — nothing there ships, and deleting it would remove the
      only way to re-measure the menu)

- [x] `[T]` `StatusPresentation.iconState` — idle / armed / warning, so an unchanged image is
      never assigned twice (4 checks, suite 90). Written after an 8 min soak measured **0.49 %** of a
      core from re-assigning `button.image` on every 5 s probe, against the 0.15 % armed gate
- [x] `[V]` re-measured armed + latency on the rebuilt app: **0.067–0.173 %, median 0.10 %** over
      five runs (three 60 s windows, one 240 s, one 300 s); footprint 13.94–14.48 MB

## If a gate is missed

Follow `PERFORMANCE_BUDGET.md` §6 in order. Record which rung was used and why in
`MEASUREMENTS.md`. Do not "fix" a missed budget by removing a test, a confirmation dialog or an
error message.
