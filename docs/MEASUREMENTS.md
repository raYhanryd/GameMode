# MEASUREMENTS.md

Measured results and the protocol used. Every number here is a measurement, not an estimate.
Spike figures are labelled **provisional**: M5 repeats every state three times before anything is
published as final.

Machine: macOS 27.2.1 (26B131), arm64, MacBookAir10,1, 8 GB, 8 cores.
Toolchain: Swift 6.4.2, Command Line Tools only. Release build, ad-hoc signed bundle.
Artifact measured: `dist/GameMode.app` — `arm64`, `Identifier=local.gamemode`, ad-hoc sealed;
strict verification passes on a stripped copy in `/tmp` (see defect 1: in place, the file provider
re-adds xattrs that strict verification rejects, while non-strict passes).

The `spikes/` harnesses named below are kept as source only — their built binaries are not
committed. Rebuild one with `swiftc -O spikes/<name>.swift -o spikes/bin/<name>` (Swift) or
`cc -O2 spikes/<name>.c -o spikes/bin/<name>` (C). Accessibility-based read-back through
`spikes/status_click` needs a TCC grant that is lost on every recompile; use
`--dump-menu` with `GAMEMODE_DUMP_SETTLE_MS` instead.

## Protocol

```bash
# startup: exec -> status item + icon created (in-app diagnostic, no external instrumentation)
dist/GameMode.app/Contents/MacOS/GameMode --print-launch-ms

# footprint: own process, no sudo, 60 s settle, three reads
footprint -p <pid> | grep phys_footprint

# CPU: exact seconds from rusage ticks over a 120 s window (41.6667 ns/tick)
spikes/bin/rusage_probe <pid> 120

# context
pgrep -x GameMode | wc -l
ps -o rss=,time= -p <pid>
```

Not measured, and why: per-process **idle wakeups** require Activity Monitor or root
(`powermetrics`, `timerfires`). M1 creates no timer, dispatch source or run-loop source, so the
structural claim is checkable by inspection — but it is **not** reported as a measurement. Menu-open
footprint belongs to M3.

## M1 — release bundle (2026-11-24)

| Metric | Result | Gate | Verdict |
|---|---|---|---|
| Startup, warm (4 launches after the first) | 133.7, 126.1, 132.1, 134.9 ms → **mean 131.7 ms**, range 126.1–134.9 | ≤ 150 ms | **met** |
| Startup, first launch after a build | 877.4 ms (658.0–1245.9 across four builds) | documented one-off | **documented** |
| `phys_footprint`, idle (3 reads after 60 s) | **11.70 MB** (12,272,528 B); `footprint` prints `12 MB` ×3. One campaign only — the same binary spans 12.27–14.88 MB across campaigns (see the RAM pass below) | ≤ 14 MB | **met** |
| CPU over a 120 s idle window | **0.000 s → 0.00 %** of one core | ≤ 0.10 % | **met** |
| App-created timers, idle | **0** — no timer, dispatch source or run-loop source in the codebase | 0 | **met by construction** |
| Processes | 1 | 1 | **met** |
| Status item + symbol at launch | `status_item=true image=true` on all 5 launches | required | **met** |
| RSS (context, not the budget) | 68,320 KB (69,959,680 B resident) | — | — |
| Test suite | 7/7 checks pass (`scripts/test.sh`); `--self-check` exits 1; two source mutations each caught by the expected test | all green and provably able to fail | **met** |
| Bundle | `arm64`, `LSUIElement=true`, `local.gamemode`, strictly valid ad-hoc signature | required | **met** |
| LaunchServices launch | `open dist/GameMode.app` → exactly 1 process, `kill` → 0 processes | required | **met** |

Notes:

- Footprint is **below** the spike's 12.92 MB because M1 has no ICMP, no timer and no accessibility
  churn: 11.70 MB is the true floor for this shape.
- Cumulative CPU at 60 s was 0.124 s (all of it startup); the 120 s *delta* was 0.000 s — below the
  41.67 ns resolution of a single tick spread over 120 s.
- The first-run spike (0.66–1.25 s) is code-signing validation and cold paging after a fresh build.
  Warm launches settle at ~132 ms. Both are reported so neither is mistaken for the other.

## M1 RAM optimization pass (2026-11-25)

Goal: get below 11.70 MB. Result: **no safe, repeatable reduction exists; shipping code is
unchanged.** Numbers below are `proc_pid_rusage` bytes, not the `footprint` MB rounding.

### Method

- `spikes/bin/rusage_probe <pid> 1` → exact `phys_footprint` bytes.
- Interleaved **ABBA** (`spikes/ab.sh`), 3 rounds, 10 s settle, medians compared. Sequential blocks
  are invalid here: the same binary measured **12.27 MB and 14.88 MB** in different windows, and two
  runs in one batch spiked to 21.7 and 23.1 MB. The drift belongs to the machine (8 GB, a 358 MB
  Freebuff renderer and Firefox resident), not to the code.

### Experiments (medians, interleaved)

| Change | A | B | Δ | Verdict |
|---|---|---|---|---|
| Menu built at launch vs not built (`--no-menu`) | 12.63 MB | 12.55 MB | ~0, ranges overlap | the menu object graph is free → **lazy menu rejected** |
| `settings.gamingMode` via UserDefaults vs constant | 14.95 MB | 14.93 MB | **0** | replacing `UserDefaults`/`CFPreferences` would buy nothing |
| SF Symbol vs plain drawn template image | 12.76 MB | 12.30 MB | **−0.46 MB** (−0.69 MB at higher pressure) | the only real code-attributable cost — and it *is* the icon |
| `-O` (default) vs `-Osize` | 12.70 MB | 12.79 MB | +0.09 MB (noise), binary +2,368 B | no footprint effect: `__TEXT` is clean |
| Menu opened once, then closed | 12.6 MB idle | 19.8–20.8 MB | **+7.5 MB, permanent** | AppKit tracking machinery; the ratchet is one-way |

### Attribution of the idle footprint

| Part | Size | Evidence |
|---|---|---|
| **Our code and data** | `__DATA` **2,280 B**, `__TEXT` 32 KB (clean, not charged) | `size -m` |
| One SF Symbol (the icon itself) | 0.46–0.69 MB | A/B above |
| AppKit/Foundation/CoreGraphics/Swift runtime: Malloc Small 6.8 MB, Malloc Metadata 0.85 MB, page table 0.64 MB, `__DATA_DIRTY` 1.2 MB, `__AUTH` 0.34 MB | ~11.9 MB | `footprint -p` region table |
| NSMenu after the first open | +7.5 MB, once, never returned | measured |

### Conclusion

**12.4–12.9 MB (median 12.62 MB over 6 launches) is the practical floor** for an AppKit status item
that owns a system icon. An independent bare AppKit agent measures 10.8 MB, and our difference is
the icon plus framework state — not our code. Every candidate either did nothing, made the binary
bigger, or traded the icon away, so none was shipped. Kept for M5: re-run this A/B on a quiet
machine before publishing a final number.

## Gaming Mode on — idle baseline (2026-11-25, M1 code)

The state M1 was delivered without measuring: `gamingMode = true`, icon filled, no probe yet (no
network code existed in M1). 60 s settle, three byte-precision reads, one launch.

| Metric | Result | Gate | Verdict |
|---|---|---|---|
| `phys_footprint`, Gaming Mode on | 12,141,432 B ×3 → **11.58 MB** (`footprint`: `12 MB` ×3) | ≤ 14 MB | **met** |
| Menu item state | `READY … status_item=true image=true menu_on=true` | must read on | **met** |
| CPU over each 1 s read | 0.000 s → 0.00 % | ≤ 0.10 % | **met** |
| RSS (context) | 22,640 KB | — | — |

`defaults read local.gamemode gamingMode` returned `1` for the run and `0` afterwards; the app was
then killed (`pgrep -x GameMode` → 0). Gaming Mode on costs **nothing** in M1 — it only swaps the
symbol — so 11.58 MB is the same floor as the off state, measured in a quieter window than the
12.62 MB median campaign.

## M2 — latency (2026-11-25)

39 checks pass (7 from M1, 32 new). Two source mutations were each caught by the expected test:
`ICMPChecksum.compute` returning 0 failed `checksumKnownVector` + `checksumOddLengthPadLastByte`;
`TitleGate` ignoring its floor failed `gateRequiresAChangeAndThirtySeconds`. The suite is also run
with `--self-check` (must exit 1).

Protocol additions:

```bash
# accuracy: the shipped probe path, one probe, then exit (diagnostic flag)
dist/GameMode.app/Contents/MacOS/GameMode --probe-once
# repaint cadence: --print-launch-ms also logs every status-item paint
PAINT t=126789.8 title="● 19 ms"
```

| Metric | Result | Gate | Verdict |
|---|---|---|---|
| Latency vs `/sbin/ping` | interleaved 8 pairs: ping median **33.71 ms**, probe median **31.78 ms** → **1.9 ms** apart (link itself: 26–52 ms single pings, stddev 30 ms over `-c 5`) | ±2 ms | **met, marginally** — on a noisy link, medians are the only comparable figure |
| Failed probe | unresolvable host → `probe … failure`; timeout is a loss, never `0 ms` | never 0 ms | **met** |
| `phys_footprint`, armed | 13,976,464 / 13,992,848 / 13,992,848 B → **13.33–13.34 MB** | ≤ 15 MB | **met** |
| CPU, armed, over 120 s | **0.118 s → 0.10 %** of one core (4 paints + ~40 probes) | ≤ 0.15 % | **met** |
| Repaint cadence | 3 paints in 60 s, **30.1 s apart**, 12 ms each | floor honoured | **met by measurement** |
| TCP fallback | **now exercised** by forcing the path (`--probe-once --tcp`): 49.09 ms to `1.1.1.1:443`, 1 s timeout to an unreachable host | labelled "TCP connect" | **met** |

**One gate was missed before it was met.** With the 15 s repaint floor the armed state measured
**0.247 s / 120 s = 0.21 %**, against a 0.15 % budget. The decomposition is exact: 8 paints × 12 ms
+ 40 probes × 1.7 ms ≈ 164 ms. Cut ladder rung 1 (`PERFORMANCE_BUDGET.md` §6) was applied —
repaint floor 15 s → 30 s — and the same run then measured **0.118 s / 120 s = 0.10 %** (4 paints ×
12 ms + 40 probes × 1.7 ms ≈ 116 ms). Nothing else was changed between the two runs.

Not measured: the menu's latency row and the target/cadence items were not viewed on screen
(this round had no visual check), and armed CPU is a single 120 s window, so M5 still repeats it.

### M2 follow-up — failure reasons, defaults, menu content (2026-11-25)

**Failure reasons.** `ProbeOutcome.failure` now carries why: `.timeout`, `.unresolved`,
`.socket(errno)`, `.badReply`. The menu row names whichever happened. Measured through the shipped
path (`--probe-once`) and in the menu itself (`--dump-menu`):

| Situation | `--probe-once` | Menu latency row |
|---|---|---|
| 1.1.1.1 answers | `success ms=23.68` | `ICMP echo · 27 ms · avg 27 · min 27 · max 27 · loss 0%` |
| `no-such-host.invalid` | `failure reason=unresolved` | `ICMP echo · can't resolve no-such-host.invalid · loss 100%` |
| `192.0.2.1` (TEST-NET-1) | `failure reason=timeout` in 1.09 s | `ICMP echo · no reply within 1 s · loss 100%` |
| errno path | unit-tested (`socket 61` → `socket error 61: Connection refused`) | same text |
| forced TCP (`--tcp`) | `mode=TCP connect success ms=49.09`; unreachable host → `failure reason=timeout` | `TCP connect · 49 ms · avg 49 · min 49 · max 49 · loss 0%` |

The 1.09 s wall time matches the 1 s `poll` timeout, so a timeout is reported as a timeout rather
than as an instant failure.

**Defaults changed on the user's direction.** A round trip to one host says nothing about a game
server's location, so `Latency monitoring` is **off by default** and the shipped cadence is **5 s**
(menu offers 1/2/5/10/30). With it off, Gaming Mode still creates **no timer and no socket**.

| State (measured this round, 60 s settle, 3 reads, then 120 s of CPU) | `phys_footprint` | CPU | Paints | Gate |
|---|---|---|---|---|
| Gaming Mode on, latency off (**shipped default**) | 12,583,824 B ×3 → **12.00 MB** | **0.019 s → 0.02 %** | 1 (launch) | ≤14 MB / ≤0.10 % **met** |
| Gaming Mode on + latency on, 5 s cadence | 14,009,232 B ×3 → **13.36 MB** (13.50 MB after the window) | **0.133 s → 0.11 %** | 3, 30.0/35.0 s apart | ≤15 MB / ≤0.15 % **met** |

**Menu content verified, appearance not.** `--dump-menu` runs the menu-open path after one
synchronous probe and prints every row; it showed the expected items, the cadence tick on 5 s, the
latency row disabled, `Refresh now` enabled only when armed, and the latency row hidden with the
item icon-only when Gaming Mode is off. A screenshot was **not possible**: `screencapture` failed
with *could not create image from display* — the agent's host process has no Screen Recording
permission, so nothing visual was checked. The 74 pt title width and the monospaced font are
unverified on screen.

**Cleanup from the review.** `tick(force:)` lost its unused parameter (`Refresh now` could never
choose a different path); the two-symbol cache replaced a dictionary keyed by `Bool`; the three
duplicate `MonitoringPlan.make` calls became `makePlan()`; `LatencyProbe.probe` lost its unused
`now:` argument and `TargetResolvePolicy.isResolved` was deleted.

## M3 — monitoring on demand (2026-11-25)

70 checks pass (27 new). The menu is sampled **only while it is open**, and the menu's contents were
read back through the Accessibility tree — a real UI check, since screenshots are impossible here.

### How the menu was opened and read

`screencapture` is refused on this host (no Screen Recording permission), and AX exposes **no**
`AXExtrasMenuBar` for a status-item app (`kAXErrorNoValue`). Its accessibility tree does contain
`AXMenuBar → AXMenuBarItem` with our label, so `spikes/bin/status_click` presses that item through
AX and then walks the open menu's `AXMenuItem` children. That gives both the gate and the rows:

| State (menu opened by AX press) | Closed | Menu open (3 reads) | After close | Gate |
|---|---|---|---|---|
| Gaming Mode on, latency off | 12,960,656 B → **12.96 MB** | 22,234,048 / 22,053,824 / 21,808,064 → **21.81–22.23 MB** | 21.81 MB | ≤ 26 MB **met** |
| Gaming Mode on + latency on | 14,140,304 B → **14.14 MB** | 22,791,104 / 22,594,496 / 22,594,496 → **22.59–22.79 MB** | 22.59 MB | ≤ 26 MB **met** |

Rows observed with latency on (verbatim from AX):

```
ICMP echo · 139 ms · avg 120 · min 81 · max 140 · loss 0%
Minecraft — not running
Roblox — not running
CPU 21% · Memory Normal · Thermal Nominal (macOS reports)
Heavy background apps
Freebuff · 0% of a core · 86 MB
Firefox · 0% of a core · 540 MB
Discord · 0% of a core · 103 MB
```

System CPU cross-check: ours **21 %**, `top -l 2` reported 10.31 % user + 6.83 % sys = **17.1 %** busy
at that moment. Same order, different windows — see the gap note below.

### Three defects the menu itself exposed

1. **Helpers were listed as apps.** The first run showed `Freebuff Helper (Renderer) · 36 %` and
   `plugin-container`. A helper lives inside another bundle and is not an app the user can quit as
   a unit, so the filter now requires `NSRunningApplication.activationPolicy == .regular` and
   excludes `/Contents/Frameworks/` and `/XPCServices/` paths. Re-measured: only Freebuff, Firefox,
   Discord remain.
2. **Menu sampling starved the probe queue.** Both ran on one serial queue, and the 1 s pose gap
   pushed probes past their 1 s `poll`, producing a false `no reply within 1 s · loss 50%` row in
   the menu. Sampling moved to its own queue; the next run measured `loss 0%` over 5 probes.
3. **A wrong word in the accessibility label.** With latency monitoring off the label read
   "GameMode, Gaming Mode on, no response", implying a probe had failed. It now reads "GameMode,
   Gaming Mode on" when nothing is probing.

### World-loaded evidence (level 3)

**Where the log is.** This Mac's instance keeps its game folder at
`<instance>/minecraft/logs/latest.log` — not `<instance>/logs/`, and not `.minecraft/`. The first
build looked in `<instance>/logs/`, a directory that does not exist, so level 3 could never fire.
The check now tries both `minecraft/` and `.minecraft/` (both are legitimate Prism layouts) and
uses the first that exists.

**How it is read.** `latest.log` is truncated at each launch, so the whole file is this session. It
is streamed in 256 KB chunks — a fixed tail is not enough, because this session's log was
**132,112 bytes after half an hour** of chat, which pushes the join line out of any 64 KB window.
Markers are matched in order and the last one wins: `Loaded 460 advancements` means a world, a
later `Stopping worker threads` means back at the title screen. A log older than this JVM's start
time is never evidence, and `Loaded 31 mods` is explicitly not a world.

**Checked against real session bytes** (2026-11-24, Fabric 26.1.2, multiplayer):

| Real log, cut at | Scan | Fresh log | Verdict |
|---|---|---|---|
| line 1330, just after `Loaded 460 advancements` | world loaded | yes | **playing** |
| line 1410, just after the 15:19:52 portal's two stop/start pairs | world loaded | yes | **playing** |
| line 1600, just after the 15:44:06 `Stopping worker threads` | not loaded | yes | started |
| the whole file (mtime 12:50 UTC) against a JVM started now | not loaded | no | started |

The portal cut is the one that exposed defect 5 below: the old rule read the 15:19:52 stop/start pair
as leaving the world and said "started" for the next 24 minutes. It now reads playing across the
portal and started only at the real 15:44:06 leave.

So the path, the ordered unload rule and the freshness guard are exercised on real Minecraft output,
not only fixtures (`spikes/bin/worldload_probe`). What is still unobserved is a **live** JVM: the
row flipping in the open menu while a real world loads.

### Review pass over the M3 code (fresh eyes) — five defects, all fixed

1. **Wrong log location** — see above; level 3 was dead code in practice.
2. **A 64 KB tail lost the join line mid-session** — replaced by a streaming, ordered scan.
3. **Two instances lost their name** — grouping overwrote the instance name with "Minecraft", and
two running instances were shown without saying so. The busiest keeps its own name and the row now
reads `Fabulously Optimized (2 running)`.
4. **The menu claimed "nothing above 5 %" before measuring** — the header and that row appeared the
instant the menu opened, a second before the first pose finished, and its wording described a
threshold the filter never applied. Both now wait for the report; the wording is "no other apps
running".

5. **Every resource-pack reload and portal transition read as leaving the world.** Measured
   below: 554 of 761 stops are the stop/start pair (552 adjacent, 2 with two voicechat lines in
   between); a real leave's next restart is at least eight lines away and has a teardown line
   first. `WorldLoadCheck.Scan` now holds the stop for **four lines** and clears only when none of
   them is `Started <n> worker threads`. Tests:
   `worldLoadIgnoresResourcePackReload`, `worldLoadIgnoresDimensionChange`,
   `worldLoadClearsWhenTheClientReallyLeaves`.

Deleted as unnecessary: `SystemProbe.evidence` (a second copy of the evidence rule),
`BackgroundApps.reason` and `DetectedGame.summary` (tested but never shown anywhere), and
`DetectedGame.instanceID` (write-only). `PrismLaunchArgs` parsed the instance id and root twice; it
now reads the path once. 83 tests pass.

### All 68 past session logs — corpus audit (2026-11-25)

The shipped `WorldLoadCheck.Scan` was run over every gzipped Prism session log on this Mac
(`spikes/bin/worldload_probe - --quiet`, one `gzcat` per file), and every verdict was cross-checked
against an independent awk pass. **All 68 verdicts agree.**

| Marker | Lines | Sessions |
|---|---|---|
| `Loaded <n> advancements` (n > 0) | 400 | **60 / 68** |
| `Preparing spawn area:` | 167 | 21 / 68 |
| `Time elapsed:` | 26 | 21 / 68 |
| `joined the game` | 30 | 21 / 68 |
| `Stopping worker threads` | 761 | 59 / 68 |

- **60 sessions entered a world, and all 60 wrote an advancement line.** 39 of them are
  multiplayer-only: no `Preparing spawn area:`, `Time elapsed:` or `joined the game` (those are
  integrated-server lines). On this corpus the advancement line covered multiplayer completely —
  every world session had one.
- **554 of 761 stop lines are resource-pack reloads**, followed by `Started <n> worker threads`
  (552 on the next line, 2 after two interleaved voicechat lines). The 2026-11-24 session does it
  twice at 15:19:52 walking through a portal. The old rule cleared "playing" at each pair and had
  no load marker until the next join.
- In-world time over 43.27 h of logged session: **16.74 h (38.7 %) under the old rule, 22.33 h
  (51.6 %) with the lookahead** — 5.58 h of real gameplay shown as "started", in 30 sessions and
  none the other way.
- **4 sessions ended while still in a world** (`2026-08-06-2`, `2026-08-06-7`, `2026-11-06-4`,
  `2026-11-06-5`); the old rule showed 2, because the other two had a reload after the last join.
- 8 sessions never entered a world: seven launcher-only logs of 1 s–3 min, and one 31-minute
  launcher-only session. No world means no false "playing".

### Not measured

- **Per-app CPU vs `ps` (±20 %).** Every busy process on this machine during the run was a helper
  (Freebuff Helper at 45.7 %, plugin-container), and helpers are excluded by design. No regular app
  was under load, so the comparison had no subject. The arithmetic is unit-tested (0.5 s over 5 s
  = 10 %).
- **Roblox row.** Was unverified here; closed on 2026-11-26 — `Roblox running` at the Home screen, never "playing" ("Live level 1 / 2 / 3 pass" below).
- **Visual appearance.** Still no screenshot; alignment, truncation and the 74 pt title width were
  not viewed.

## M4 — Gaming Mode and quitting (2026-11-25)

89 checks pass (this pass added row wording with and without an instance, the Rosetta note only
when `P_TRANSLATED`, the exit watch's sentence and the warning icon rule; the review pass added the
system row with and without Low Power Mode and the "checking…" rows. The 7
state-machine/policy/hidden tests were added with the core earlier).

### What is wired

- **Enable scans once, then arms.** The menu toggle and a persisted Gaming Mode at launch both go
  through `GamingMode.transition`; `scanning` classifies the running processes (so a quit can never
  target a game pid) and arms on the main thread. The rows' evidence comes from the menu's own
  two-pose report, not from the scan. Disable is one transition from any state, a late scan result
  cannot arm a disabled app, and a disable-then-enable starts a new scan (`scanToken` invalidates
  the first).
- **Rows carry the three actions.** Each of the five app rows has a submenu: `Quit…`,
  `Hide this session`, `Never suggest`. Quit… runs `QuitPolicy.decide` (regular app, not a detected
  game pid, not us) → a confirmation naming the app, its measured CPU and footprint →
  `NSRunningApplication.terminate()`, or `SIGTERM` for a bare pid → **one** check five seconds later
  → a "Still running" alert with `QuitWatch.stillRunningText` if it survived. Nothing escalates and
  no `SIGKILL` path exists.
- Hide removes the row for this session; Never suggest persists it (case-insensitive) and removes
  the row now. Both are re-filtered from the same list the report used.

The rows, read back through the Accessibility tree with Gaming Mode on (verbatim titles):

```
Minecraft — not running
Roblox — not running
CPU 14% · Memory Normal · Thermal Nominal (macOS reports)
Heavy background apps
Freebuff · 0% of a core · 87 MB      ▸ Quit… / Hide this session / Never suggest
Discord · 0% of a core · 104 MB     ▸ Quit… / Hide this session / Never suggest
Firefox · 0% of a core · 538 MB     ▸ Quit… / Hide this session / Never suggest
```

### Gate: disable → 0 wakeups and ≤ 14 MB within 5 s; 100 cycles add ≤ 2 MB

| Step | `phys_footprint` | Gate |
|---|---|---|
| armed at 60 s (three launches, 60 s settle) | 13,304,744 / 13,255,568 / 12,977,040 B → **12.38–12.69 MB** | ≤ 14 MB **met** |
| first open / after close | 22,823,872 (21.77 MB) / 22,561,728 (21.52 MB) | ≤ 26 MB menu gate **met** |
| 100 open/close cycles, 93 s | 22,774,720 → 23,839,680 B → **+1.02 MB** | ≤ 2 MB **met** |
| disable via the menu row, 5 s | 22,381,528 B → **21.34 MB** | ≤ 14 MB **not met** |
| same, 15 / 30 / 60 s | 21,382,104 / 21,382,104 / 20,972,504 B → **20.00–20.39 MB** | still above 14 MB |
| second run, disable at 5 / 15 / 30 s | 21,234,648 B → **20.25 MB**, flat | reproduces |
| Gaming Mode off, no menu opened (60 s, 60 s CPU window) | 12,567,488 B → **11.99 MB**, **0.00 % CPU** | ≤ 14 MB / ≤ 0.10 % **met** |

The retention is AppKit's menu machinery, not our model: the menu is the only way to press
"Gaming Mode", and after the first open roughly 8 MB stays allocated even once the menu is closed
and the timer is gone. `malloc_zone_pressure_relief(nil, 0)` was tried on the disable path and did
**not** release it (21.38 → 21.23 MB), so that line was not kept. The literal gate is therefore met
when the menu has never been opened and missed after it has; that is recorded below rather than
hidden by measuring from a fresh process.

**Wakeups were not measured.** Per-process idle wakeups need Activity Monitor or root
(`powermetrics`, `timerfires`), neither of which is part of this workflow. What is measured is the
consequence: Gaming Mode off costs **0.00 % CPU over 60 s**, and the only timer is cancelled by
`stopTimer()` (the `MonitoringPlan` test asserts `timerCount == 0` when Gaming Mode is off).

**Hide / Never suggest, exercised live.** Pressing `Never suggest` on the `Freebuff · 1% of a core ·
87 MB` row through the Accessibility tree wrote exactly `neverSuggest = (freebuff)` to
`local.gamemode`, so the row's tag maps to the app it names. The key was deleted afterwards and the
setting restored. `Hide this session` shares that render/filter path but was not pressed.

### Not measured

- **Live game session.** Closed on 2026-11-26: a real Prism session produced `playing`, the flip back
to the title screen produced `started`, and Roblox produced `running` ("Live level 1 / 2 / 3 pass").
- **Quit… on a real background app, and the 5 s watch with a real app.** Not exercised: quitting one
  of the user's apps to test a dialog is not something to do unasked. The decision logic, refusal
  order and deadline are unit-tested; the dialog and `terminate()` call are reviewed, not run.
- **Visual appearance.** Still no Screen Recording permission; the rows above are the AX text.

## M5 — finish (2026-11-25)

89 checks. Three runs per state on the release build, 60 s settle then a 60 s CPU window
(`ps -o time=` before and after). **Protocol note:** `PERFORMANCE_BUDGET.md` asks for runs of at
least 5 min; these are 2 min, so this is a short-run spread, not the long-run one.

| State | `phys_footprint` 60 s → 120 s | CPU over 60 s | Gate |
|---|---|---|---|
| Gaming Mode off, latency off | 12,567,488 → **11.99 MB**; 12,714,920 (12.13) ×2 | **0.00 %** ×3 | ≤ 14 MB, ≤ 0.10 % **met** |
| Gaming Mode on, latency off (default) | 13,206,416 (12.59); 13,190,032 (12.58); 13,157,264 (12.55) → 12,714,896 (**12.13**) | **0.00 %** ×3 | ≤ 14 MB, ≤ 0.10 % **met** |
| Gaming Mode on, latency on, 5 s | 14,517,136 (13.84) → 13.67; 14,615,440 (13.94) → 13.72; 14,435,216 (13.77) → **13.59** | **0.08 %** ×3 | ≤ 15 MB, ≤ 0.15 % **met** |

Final build sanity run after the last two fixes (warning icon, exit-watch pid probe):
13,026,192 B = **12.42 MB**, 0.15 s CPU over 120 s = **0.00 %**.

### `terminate()` and the Automation permission (question open since M0)

Tested with an empty TextEdit launched by the probe itself, twice:

```
terminate sent=true pid=3225
gone at ~200 ms: isTerminated=false killAlive=false
```

No permission prompt appeared and no Automation grant was ever made. So Quit… on a background app
does not need the Automation permission; `terminate()` is enough.

The same probe found a defect before it shipped: **`NSRunningApplication.isTerminated` stayed false
on both runs while `kill(pid, 0)` already said the process was gone.** The 5 s watch therefore uses
the pid probe only — otherwise every real quit would have produced a false "still running" alert.

### Icons

Three template SF Symbols, each `NSImage` created once and swapped on state change:
`gamecontroller` (Gaming Mode off), `gamecontroller.fill` (armed), `exclamationmark.triangle.fill`
(armed **and** the last probe failed — a warning only exists when something is probing). No
animation, no drawing loop. Not visually inspected (no Screen Recording permission).

### Review pass (fresh eyes) — six findings, all fixed

1. **Low Power Mode was never shown.** It is in the V1 scope and in the spec's system row, and it
   had silently dropped out of M3's build list. It is now part of `MenuReport.systemTitle`, named
   only when macOS reports it on, with tests for on and off.
2. **A real actor-isolation violation, caught by the Swift runtime.** The menu's sampling
   `DispatchWorkItem` was created inside a `@MainActor` method, so its closure inherited main-actor
   isolation, and `samplingQueue.async(execute:)` then ran it off the main thread. The app logged
   `warning: data race detected: @MainActor function at GameModeApp/AppDelegate.swift:375 was not
   called on the main thread`. Sampling now uses a `@Sendable` closure with a token; two menu opens
   on the rebuilt app produced an empty log.
3. **Two tested-but-unused helpers.** `QuitWatch.isOverdue` was never called (the watch relied on
   the timer firing on time) and `StatusPresentation.accessibilityLabel` was only used by its own
   tests. The exit check now enforces the deadline with `isOverdue`, and `LatencyText.accessibility`
   delegates the mode-only label, so both are load-bearing.
4. **"Not running" was a guess before the first scan.** The rows now say `checking…` while the scan
   is in flight.
5. **Report assembly was duplicated** between the one-shot scan and the menu sample — adding Low
   Power Mode required editing both. One `report(...)` helper now serves both.
6. **Measured rows repeated the previous open's numbers for ~1 s.** A CPU figure or a "playing" row
   from an earlier open is not this open's measurement, so the game rows now read `checking…` on
   open and the system row stays hidden until this open's report lands. Verified on the built app:
   `--dump-menu` (which prints rows immediately after `menuWillOpen`) shows `Minecraft — checking…`,
   `Roblox — checking…`, `CPU —` hidden and the apps header hidden; a live open one second later
   shows the measured rows. The one-shot scan then had no report left to build, so it is now a
   classification pass and no longer reads the game log on enable.

Also corrected while reviewing: `CLAUDE.md` said "three diagnostic flags" over a list of four; the
architecture's "off menu is three items" predates M2's latency controls; TODO claimed a 3 s cadence
option that does not exist (the menu offers 1/2/5/10/30 s).

### The CPU regression the soak found, and its fix

The second review's icon work made `renderIcon()` assign `button.image` after **every** probe. That
looked free and is not: assigning the image invalidates the status item even when it is the same
image. An 8 min soak (armed, latency on, menu closed, `spikes/soak.sh`) measured the cost:

```
t=1min footprint=15106960 fds=33 cputime=0:00.40
t=4min footprint=15057808 fds=33 cputime=0:01.23
t=8min footprint=15319952 fds=33 cputime=0:02.37
done            app log empty
```

**2.37 s of CPU over 8 min = 0.296 s/min ≈ 0.49 % of a core**, against the 0.15 % armed budget.
Memory and fds were flat (15.10–15.32 MB, 33 fds), so only the repaint was wrong.

Fixed the way the title already was: `StatusPresentation.iconState` returns `idle` / `armed` /
`warning`, the app keeps the last one and returns before touching `button.image` when it has not
changed, and each state's `NSImage` is created once (`spikes`-free; 4 new checks, **90** in the
suite). The build used for the runs below includes that change plus every other review fix.

Re-measured on the rebuilt app, armed + latency on, menu closed, target `1.1.1.1` (probes
succeeding, 18–54 ms):

| Protocol | Footprint | CPU |
|---|---|---|
| 60 s settle + 60 s window (M5's protocol) | 13.94–14.37 MB | **0.083 %**, **0.117 %**, **0.067 %** |
| 60 s settle + 240 s window | 14.48 MB | 0.117 % |
| 60 s settle + 300 s window | 14.35 MB | **0.173 %** |

**Median 0.10 %, range 0.067–0.173 %, against the ≤ 0.15 % gate.** Down from 0.49 %, and the
remaining cost is the designed one: twelve ~1.7 ms probes and two ~12 ms menu-bar repaints a minute.
The one 300 s run at 0.17 % is reported rather than dropped; it is the widest sample and I could not
attribute it to any code path (`sample -p` over 3 s showed all three threads parked in their run
loops, no busy loop, peak footprint 14.5 MB). It most likely caught system-level wakeups the app did
not cause, but that is an explanation, not a measurement.

A `sample` run over the fixed process also confirms the shape: main thread, `NSEventThread` and the
work queue are all idle in their loops — the app is woken by timers, it does not poll.

Observed and left alone: `finishProbe` also rewrites the hidden `latency` menu row every 5 s while
the menu is closed (`menuWillOpen` already refreshes it). It is a string assignment, not a menu-bar
invalidation, and the numbers above are under budget with it, so it was not changed.

### Not run

- **8 h soak.** Not run in this session; the 100-cycle menu pass (+1.02 MB), the three 2 min CPU
  runs and the 8 min soak above are the only growth/flatness evidence.
- **Low Power Mode while actually on.** Turning it on means changing this Mac's energy setting, so
  only the pure text (on/off) is tested; the live row is unobserved.
- **Manual scenarios that need a live game or a loaded app:** Minecraft playing (and the level-3 flip
  in an open menu), Roblox playing, Roblox Studio open, Chrome under load (per-app CPU vs `ps`),
  high memory pressure, an app refusing to quit. Fixtures and unit tests cover the logic; the live
  behaviour is unobserved.
- **Visual appearance.** No screenshot is possible on this host.

Exercised earlier and still valid: air-gapped and unresolvable targets (`--probe-once`, M2), the
menu-open path and rows (AX, M3/M4), 100 open/close cycles and disable (M4).

## Live level 1 / 2 / 3 pass (2026-11-26)

One real session on this Mac, rows read from the app's own menu-open path (`--dump-menu` with
`GAMEMODE_DUMP_SETTLE_MS=2200`, so the two-pose report had landed before printing):

| Time | What was on screen | Row |
|---|---|---|
| 17:15 | in world "New World", paused | `Minecraft playing · Fabulously Optimized` |
| 17:18 | back at the title screen | `Minecraft started · Fabulously Optimized` |
| 17:20 | game quit, Prism still open | `Prism Launcher running — no game JVM` |
| 17:23 | Prism quit, Roblox player at Home | `Minecraft — not running` · `Roblox running` |

The log agreed at each step: `Loaded 1617 advancements`, `Preparing spawn area`, `raYhan_ryd joined
the game` (17:00:36), then `ThreadedAnvilChunkStorage: All dimensions are saved` /
`[FastQuit] Finished saving "New World"` (17:17:46) for the flip back to level 2.

Two things this pass settled: the level rule holds in **both** directions (leaving the world
downgrades "playing" to "started", and quitting the JVM drops to level 1, not to "not running"
while Prism is up), and Roblox never claims more than "running".

The flip is verified **across menu opens**, which is what ships: the menu takes one snapshot per
open (cut-ladder rung 3), so there is no live in-menu refresh to observe.

**Method note.** The Accessibility read-back used earlier is no longer dependable on this host: it
keys the Accessibility grant per binary, and every ad-hoc rebuild changes the CDHash, so a freshly
compiled reader gets an empty AX tree (the app logs the resulting TCC request). `--dump-menu` runs
the same `menuWillOpen` → report → level-3 path inside the app and needs no TCC grant.

## Follow-up polish (2026-11-26)

Three small items, test-first:

1. **`Reset hidden apps`.** `HiddenApps.forgetAll()` clears the session set and removes the
   `neverSuggest` key; the row hides itself when nothing is hidden. New check
   `hiddenAppsCanBeForgotten` (suite **91**). Verified on the built app: with
   `neverSuggest = (discord)` the row prints `hidden=false` and the Discord row is gone; with the
   key deleted it prints `hidden=true`.
2. **`Refresh now` → `Re-probe latency`.** The old name promised a refresh of the rows the user is
   looking at, which cannot happen — pressing a row closes the menu. The action was always right
   (one probe, which is what updates the status item), so the label changed, not the behaviour.
3. **`--dump-menu` no longer calls every submenu "cadences".** App rows now print
   `submenu: Quit… Hide this session Never suggest`.

### Per-app CPU vs `ps` — why this check stays open

Attempted live with Firefox under load. Firefox is multi-process: the CPU sits in a content
process (`plugin-container`), while our row and `ps` both read the coordinator pid
(`NSRunningApplication.processIdentifier`), so the two numbers describe different work — measured
3.3–4.3 % from `ps` against 2–8 % in our row in the same seconds. Helpers are excluded from the
list by design, so this is the app's model, not a sampling bug.

The arithmetic stays unit-tested (`0.5 s over 5 s = 10 %`). A live ±20 % cross-check needs a
single-process regular app under steady load; none is installed on this machine
(no VLC/HandBrake/Blender), and a synthetic burner is not a regular app.

## Defects found and fixed during M1

1. **Bundle was never actually signed.** `codesign` failed silently (error redirected) with
   *"resource fork, Finder information, or similar detritus not allowed"*, because the project lives
   on a FileProvider-managed Desktop and copied files carry `com.apple.FinderInfo` / `fpfs` xattrs.
   The app ran on the linker's ad-hoc signature: `Identifier=GameMode`, `Info.plist=not bound`.
   Fixed with `xattr -cr "$APP"` before signing; the script now fails loudly and prints
   `signature: valid (Identifier=local.gamemode)`. Because the file provider re-adds those xattrs
   to the folder within 2 s, `codesign --verify --strict` on the live bundle fails even though the
   seal is intact — measured: strict fails in place, non-strict passes in place, strict passes after
   stripping and on a copy in `/tmp`. The script therefore verifies a stripped `/tmp` copy.
2. **Test tooling.** swift-testing's macro plugin failed to resolve in **5 of 11 invocations** with
   no source change (3 consecutive failures once), making red/green untrustworthy. Replaced with an
   assert harness (`SPIKE.md` §8); verified by self-check and by mutation.
3. **Status item could have been invisible.** A nil SF Symbol would leave an empty item while
   `status_item=true` still passed. The diagnostic now reports `image=`, which is `true` on every
   launch.
