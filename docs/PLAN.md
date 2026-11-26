# PLAN.md

Implementation plan for a menu bar utility that watches CPU, memory pressure, thermal state and
real ICMP latency, and helps you find background apps worth quitting — for **Minecraft via Prism
Launcher** and **Roblox** only.

Planning stage. **No implementation until this plan is approved.** Evidence: `SPIKE.md` (measured),
`TECHNICAL_RESEARCH.md` (sourced), `PERFORMANCE_BUDGET.md` (budget), `ARCHITECTURE.md` (design).

---

## Decisions locked by measurement

These are no longer opinions; each has a number behind it in `SPIKE.md`.

1. **The utility never signals a game process.** No SIGTERM, no `terminate()`, no quit action on a
   Minecraft or Roblox row. A signal is not a save, and an interrupted world is not worth any
   convenience. Suggestions apply to *other* background apps only, each with confirmation.
2. **Repaints are floored.** One `NSStatusItem` title repaint costs ≈12 ms; at probe cadence that
   measured 0.46–0.58 % of a core. The floor shipped at 30 s (15 s measured 0.21 %); the probe
   cadence is the user's choice, 5 s by default (M2).
3. **Resolve the probe target once.** Per-probe `getaddrinfo` cost +8 MB and 42× the CPU.
4. **No swap or "RAM used %" in the UI.** Swap stayed at 1110.94 M through a WARN→NORMAL change,
   and free pages read 60–77 MB while the kernel reported NORMAL. Show the pressure level only.
5. **No auto-detection.** `NOTE_TRACK` is `ENOTSUP` at runtime (measured) and `NOTE_FORK` gives no
   child pid. One scan on enable is both cheaper and more accurate.
6. **Unprivileged ICMP is real** and needs no entitlement, including under hardened runtime and
   from a signed `.app` — but `recv()` includes the IPv4 header, which the parser must skip.
7. **~12.6 MB is the memory floor**, not 5–10 MB. RSS will read 50–80 MB; that is shared cache.
8. **Sandbox stays off** (`proc_pid_rusage` → EPERM for every other process when sandboxed).
9. **Latency monitoring is opt-in and coarse.** A ping to one host says nothing about a Minecraft
   or Roblox server's location, so it is **off by default**; when on, the cadence is 5 s, not 3 s.

## Scope

**In V1**

1. Menu bar item: latency when monitoring is on, Gaming Mode indicator, warning state.
2. Gaming Mode toggle, manual; enabling runs one detection scan and arms the probe timer.
3. Identify the actual game processes: the Prism-launched Minecraft JVM and the Roblox player.
4. CPU, memory pressure, thermal state, Low Power Mode — sampled only while the menu is open.
5. Background-app list: top 5 regular apps by CPU with measured memory, and a confirmed graceful
   quit **for non-game apps only**.
6. Real ICMP echo latency, loss over the last 20 probes, honest labels.
7. Settings: target, cadence, per-app hide/never-suggest.
8. `GameMode.app`, arm64, `LSUIElement`, no sandbox, no permissions.

**Out (deliberately)**

Quitting a game · automatic game-start detection · SwiftUI · FPS measurement · GPU monitoring ·
history/charts/database · launch at login · other games or launchers · force quit ·
reopen-after-quit · IPv6 · telemetry · notifications · menu bar customisation · sandboxing ·
notarisation.

## Guardrails

- Test first. No production code without a test that failed for the right reason first.
- `GameModeCore` may not import AppKit; all testable logic lives there.
- No new dependency, file or setting without saying what it replaces.
- Each milestone ends with its gate measured (`PERFORMANCE_BUDGET.md` §5), not eyeballed.
- If a gate fails, apply the cut ladder before touching the design.
- One agent, one file at a time.

---

## M0 — Verification spike — **COMPLETE** (see `SPIKE.md`)

| # | Question | Result |
|---|---|---|
| S1 | Unprivileged ICMP from our own binary | **Works**: signed `.app`, hardened-runtime binary, unsigned CLI. `SOCK_RAW` correctly refused. |
| S1b | `NOTE_TRACK` at runtime | **Fails**: `ENOTSUP`; `NOTE_FORK` works but `data=0`. |
| S2 | `swift test` with Command Line Tools | **WORKS** — 2 Swift Testing cases passed, exit 0 (`SPIKE.md` §8). |
| S3 | `proc_pid_rusage` on a same-user process | **Works**, calibrated against `ps` (3.133 s vs 3.14 s). |
| S4 | Live Prism JVM argv | **Works**: `argc=9`, instance path with a space, `EntryPoint` last. |
| S5 | Pressure sysctl from our code | **Works**: 2,2,2,2,1 over 90 s. |
| S6 | Minimal status-item footprint | **12.6–13.9 MB**; startup 110–138 ms warm, 793 ms first run. |

One unexpected result became a design constraint: the status-item **repaint** (≈12 ms), not the
probe, dominates armed-state CPU. See `PERFORMANCE_BUDGET.md` §3.

### Tooling (S2 — settled)

`swift test` runs Swift Testing on Command Line Tools only: 2 tests, exit 0, no Xcode, no package
dependency. **TDD proceeds normally.** `XCTest` is absent and unneeded; Instruments/`xctrace`
would need Xcode and is optional, not required by any gate.

## M1 — Skeleton and status item — **COMPLETE**

Result: 7/7 tests green; `dist/GameMode.app` arm64, `LSUIElement`, ad-hoc signed; idle **12.00 MB**,
**0.00 %** CPU over 120 s, **0 timers**, warm startup **132 ms** (first run after build 1246 ms);
LaunchServices launch verified, quits cleanly. Full runs in `MEASUREMENTS.md`. Tests run as `swift run CoreTests` through `scripts/test.sh`: an
assert harness, because swift-testing's macro plugin failed in 5 of 11 invocations on this CLT-only
toolchain (`SPIKE.md` §8).

Scope note — four items planned for M1 were **deferred to the milestones that consume them**:
`SystemCPUTicks` (M3), `MonitoringPlan` (M2), `StatusTitle` and `TitleGate` (M2, and only if a
numeric menu bar mode is enabled). Writing them now would have been unused code, and the icon-only
default (adopted from the ≈12 ms repaint measurement) removes the title gate's M1 role.
Delivered instead: `Settings` persistence, `StatusPresentation` strings, the shell, the bundle,
and the deterministic test runner.

**Delivered tests** (7, all watched failing first):
1. `Settings.defaultGamingModeIsOff`
2. `Settings.gamingModePersistsAcrossInstances`
3. `Settings.gamingModeCanBeTurnedOffAgain` — asserts the on state too, so a no-op setter fails
4. `StatusPresentation.symbolName` off/on
5. `StatusPresentation.accessibilityLabel` off/on

**Build**: `main.swift`, `AppDelegate`, fixed-width status item, template icon, menu with
Gaming Mode / Refresh (disabled) / Quit, `scripts/build-app.sh`.

**Gate**: idle ≤ 14 MB, ≤ 0.10 % CPU, 0 wakeups, warm startup ≤ 150 ms.

## M2 — Latency — **COMPLETE** (2026-11-25)

Result: 36 new checks, 43 in total, two source mutations each caught. Shipped `Latency.swift`
(checksum, echo build/validate, ring buffer, mode label), `TargetAddress.swift` (5 min TTL, three
consecutive failures invalidate), `MonitoringPlan.swift`, `StatusTitle.swift` (title + 30 s
`TitleGate`), `ICMPProbe.swift` (`SOCK_DGRAM`, IP header skipped, stale replies rejected, TCP
fallback) and the menu wiring (latency row, target editor, cadence submenu, working Refresh now).
Failure reasons are carried, not merged: `.timeout`, `.unresolved`, `.socket(errno)`, `.badReply`,
and the menu names the one that happened (verified live and in the menu row). Latency monitoring is
off by default (5 s cadence when on): Gaming Mode + latency off measures **12.00 MB**, **0.02 %**;
latency on measures **13.36 MB**, **0.11 %** over 120 s, 3 paints 30 s apart. Probe median
**31.78 ms** vs ping **33.71 ms** over 8 interleaved pairs (1.9 ms apart). The 15 s repaint floor measured 0.21 % and
was replaced by 30 s via the cut ladder (rung 1); that is the only budget change. TCP fallback is now exercised by forcing the path (49.09 ms to `1.1.1.1:443`, a 1 s timeout to an
unreachable host, both labelled "TCP connect" and never "ping"). Details: `MEASUREMENTS.md`.

**Tests first**
1. `ICMPChecksum.compute` — known vector, odd length, zero payload.
2. `EchoReply.parse` — **IPv4 header present** (20 B, measured), header absent, wrong type,
   wrong seq, truncated, oversized, stale.
3. `LatencyWindow` — min/avg/max, 1 timeout in 20 = 5 % loss, timeout excluded from the average,
   empty window ≠ `0 ms`.
4. `TargetAddress` cache — resolve once, reuse socket, invalidate after 3 failures.
5. Mode label — `"TCP connect"`, never `"ping"` for TCP.

**Build**: `ICMPProbe`, ring buffer, target editor (`NSAlert` + `NSTextField`), cadence submenu,
TCP fallback on `EPERM`/`EACCES`. Status item stays **icon-only by default**; a numeric title is
optional and, if enabled, must obey the 15 s repaint floor via `TitleGate`.

**Gate**: ±2 ms vs `/sbin/ping -c 5` on a quiet network (the noisy sample in `SPIKE.md` §3 does not
count); armed ≤ 15 MB / ≤ 0.15 % CPU; never `0 ms` — **met**: 1.9 ms, 13.33 MB, 0.10 %, failure
renders `— ms`.

## M3 — Monitoring on demand — **COMPLETE (one check open)** (2026-11-25)

Result: 27 new checks, 70 in total. Menu opened through the Accessibility tree and read back row by
row (screenshots are impossible on this host). Menu-open peak **21.81–22.23 MB** with latency off
and **22.59–22.79 MB** with it on, against a 26 MB gate. Three defects were found by looking at the
menu: helpers were listed as apps (now filtered by `activationPolicy == .regular`), menu sampling
starved the probe queue into false timeouts (now its own queue; loss 0 % over 5 probes), and the
accessibility label claimed "no response" while nothing was probing. **The review pass found the level-3 check pointed at a directory that does not exist**
(`<instance>/logs/` instead of `<instance>/minecraft/logs/`), plus a 64 KB tail that loses the join
line mid-session and an unload rule that was missing. All fixed and verified against this Mac's
real 132 KB session log (join → playing, leave → started, stale → started). A corpus pass over all
68 past session logs (2026-11-25) then found a fifth defect: 554 of 761 `Stopping worker threads`
lines are resource-pack reloads or portal transitions, so the old rule reported 16.74 h of the
22.33 h actually spent in-world; the scan now looks four lines ahead, bounded by the measurement. The live pass on 2026-11-26 (one real session) closed the evidence question: in world → `Minecraft
playing · Fabulously Optimized`, back at the title → `Minecraft started`, game quit with Prism open →
`Prism Launcher running — no game JVM`, Prism quit → `Minecraft — not running`, Roblox at Home →
`Roblox running` (never "playing"). The flip is verified across menu opens, which is what ships —
the menu takes one snapshot per open. **Still open:** per-app CPU vs `ps` (±20 %) — attempted with Firefox under load, but a browser's CPU
sits in content helpers that the list excludes by design, so both numbers read the same coordinator
pid and describe different work. It needs a single-process regular app; none is installed here.
Details: `MEASUREMENTS.md`.

**Tests first**
1. `ProcUsage.machTicksToSeconds` + **calibration** vs `ps -o time` (±20 %) — the 41.67 ns/tick
   conversion is already validated in the spike; keep the regression test.
2. `ProcUsage.cpuPercent` — normal, pid-reuse guard, zero elapsed.
3. `Pressure.from(sysctlLevel:)` — 1/2/4, unknown → `.unknown`, nil → `.unavailable`.
4. `Thermal.label` — four states, "macOS reports" wording.
5. `PrismLaunchArgs.parse` — fixtures from `SPIKE.md` §2: **`"Prism Launcher (Cracked): …"`**,
   quoted and unquoted forms, id containing spaces, missing `-Xdock:name`, Additional Instance Dirs.
6. `GameClassifier.classify` — Roblox player, `UnzippedBundle` copy, Studio, installer, MenuBar
   helper, Prism `EntryPoint`, Prism `JavaCheck`, vanilla `net.minecraft.client.main.Main`,
   non-Java, two JVMs (highest CPU + count).
7. `BackgroundApps.select` — regular apps only, excludes the detected game and our own pid,
   sorts by CPU then footprint, top 5, hidden/never-suggest filtered.
8. `DetectedGame.evidence` — the three levels from `ARCHITECTURE.md` §4: launcher running, game
   JVM started, world loaded. **Only level 3 may say "playing".** The plan never assigned this
   check to a milestone; M3 owns it now, and the acceptance gate stays open until a positive,
   testable level-3 signal exists (implemented in M3: the instance's `minecraft/logs/latest.log`,
order-aware world-load markers plus a freshness check against the JVM start time —
   file read only, no injection).

**Build**: `SystemProbe` (CPU ticks, pressure, process scan), the level-3 world-loaded check,
two-pose sampling on menu open, menu sections for CPU / pressure / thermal / detected game(s) /
heavy apps.

**Gate**: menu-open peak ≤ 26 MB; per-app CPU within ±20 % of `ps`; no FPS claims; no swap figure.
**Met:** menu peak 22.23 / 22.79 MB, no FPS claim, no swap figure. **Not met yet:** the per-app CPU
comparison needs a machine with a regular app under load; the arithmetic is unit-tested.

## M4 — Gaming Mode and quitting — **COMPLETE (gate met with one recorded miss)** (2026-11-25)

Result: 89 checks, 0 failures. Enabling (menu or persisted launch) scans once and arms through
`GamingMode.transition`; a disable is one transition and a late scan cannot arm the app. Every app
row carries **Quit… / Hide this session / Never suggest**: Quit… runs `QuitPolicy.decide`, shows a
confirmation naming the app and its measured CPU and footprint, sends one graceful request
(`terminate()` / `SIGTERM`, never `SIGKILL`), and checks once after 5 s. Rows now carry the instance
name and the Rosetta note only when `P_TRANSLATED`; the exit-watch sentence is tested.

Gate: **100 open/close cycles +1.02 MB** (≤ 2 MB) met; armed 12.38–12.69 MB met; Gaming Mode off
**11.99 MB, 0.00 % CPU over 60 s** met; **disable after the menu has been opened sits at 20–21 MB,
not ≤ 14 MB — missed**, because AppKit's menu machinery retains ≈8 MB (measured;
`malloc_zone_pressure_relief` did not release it). Wakeups themselves are unmeasurable here
(Activity Monitor or root). Details: `MEASUREMENTS.md` M4.

**Tests first**
1. `GamingMode.transition` — off→scanning→armed, armed→off cancels, double-enable no-op, disable
   during a scan discards the result.
2. `QuitPolicy` — **background apps only**: confirmation required; `terminate()` when an
   `NSRunningApplication` exists; `SIGTERM` fallback for a bare pid; never `SIGKILL`;
   **a detected game pid is never a valid target** (explicit test).
3. `HiddenApps` — session hide vs persisted never-suggest; survives relaunch.
4. `DetectedGame.summary` — "not running", instance name, Rosetta warning only when `P_TRANSLATED`.

**Build**: enable/disable wiring, one-shot scan on enable, exit watch for quit confirmation,
hide/never-suggest, Refresh.

**Gate**: disable → 0 wakeups and ≤ 14 MB within 5 s; 100 open/close cycles ≤ 2 MB growth.

## M5 — Finish — **DONE except the runs that need a game or 8 h** (2026-11-25)

- Icons (idle, armed, alert) as template SF Symbols created once, no animation — **done**, and the
alert state now has a condition (armed + last probe failed) and a test.
- `terminate()` Automation question — **answered by measurement**: an empty TextEdit quit ~200 ms
after `terminate()`, twice, with no prompt and no Automation grant. The same run found that
`isTerminated` lags the real exit, so the 5 s watch now uses `kill(pid, 0)`.
- `README.md`: behaviour, non-goals, build/install, measured numbers with protocol, limitations
  (IPv4 only, Prism only, coarse thermal state, Roblox update windows, RSS vs footprint).
- `CLAUDE.md`: commands and the "no polling when idle" rule.
- `MEASUREMENTS.md`: 3 runs per state, with the protocol and the macOS build.
- Check whether `terminate()` raises an Automation prompt — **only** affects background-app quit.
- Final measurements, release build, `lipo -archs` check.
- Manual scenario pass: Prism idle → "not running"; Minecraft playing; Roblox playing; Studio open
  → no match; Chrome heavy; high pressure; air-gapped; unresolvable host; quit refused by an app;
  disable/enable cycles.

**Gate**: `PERFORMANCE_BUDGET.md` §5 M5 plus truthful strings in every scenario.
Review pass closed three gaps: **Low Power Mode** (in the V1 scope, previously never shown) is now
part of the system row when macOS reports it on; `QuitWatch.isOverdue` and
`StatusPresentation.accessibilityLabel` were tested-but-unused and are now load-bearing (the exit
check honours the deadline, the accessibility label has one source); and the game rows say
"checking…" instead of "not running" before the first scan answers.

**Measured:** idle 11.99–12.13 MB / 0.00 %, armed 12.13–12.59 MB / 0.00 %, armed + latency
13.59–13.94 MB / 0.08 %, three runs each (60 s settle, 60 s window). **Not run:** the 8 h soak, and
the scenarios that need a live game or a loaded regular app; those are listed in `MEASUREMENTS.md`
M5 rather than claimed.

A later 8 min soak found a regression the short runs had hidden: the M5 icon work assigned
`button.image` after every probe, which measured **0.49 % of a core** against the 0.15 % armed
gate. The status item now swaps the image only when its state changes (`StatusPresentation.iconState`,
4 checks, suite **90**), and the rebuilt app re-measures at **0.067–0.173 %, median 0.10 %** over five
runs — under the gate, with the widest sample reported rather than dropped.

---

## Risks

| # | Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|---|
| R1 | ICMP blocked later by an OS change | Low | Medium | TCP fallback, relabelled; the probe is isolated behind one type |
| R2 | `swift test` breaks on a future CLT update | Low | Low | a 40-line assert runner is the fallback; verified working today |
| R3 | Prism changes argv tail or quoting | Medium | Low | three independent markers; id from `java.library.path` is authoritative |
| R4 | Roblox path/integrity changes | Medium | Medium | path-suffix match, metadata-only posture, "not running" instead of guessing |
| R5 | Footprint above 14 MB on a fuller menu | Medium | Low | cut ladder; measured menu-open is 20–21 MB against a 26 MB cap |
| R6 | Quitting a background app loses *its* unsaved work | Low | Medium | confirmation dialog names the app and the measurement; graceful signal only |
| R7 | Pressure sysctl removed | Low | Low | "Unavailable" state; no fabricated substitute |
| R8 | User expects auto-detection | Medium | Low | documented; it is the CPU/accuracy trade (`NOTE_TRACK` is unsupported) |

## Review checkpoints

1. **Now** — this plan, architecture, budget, spike evidence. No code until approved.
2. **After M1** — confirm idle 14 MB / 0.10 % / 0 wakeups on the real bundle.
3. **After M2** — latency accuracy on a quiet network; armed ≤ 0.15 %.
4. **After M4** — feature-complete; decide polish vs cut.
