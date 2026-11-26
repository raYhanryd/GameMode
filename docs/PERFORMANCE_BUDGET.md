# PERFORMANCE_BUDGET.md

Every number here is measured on this machine (`SPIKE.md` has the runs). Targets are set just
above the floor the measurements established, not at an aspiration.

**Headline: 5–10 MB idle RAM is not achievable in Swift + AppKit.** A minimal release
status-item agent measures **12.6–13.9 MB `phys_footprint`**. That is the floor, it is inside the
11–16 MB range predicted from published measurements, and the budget is written around it.

**Second headline, and the one that changed the design:** a single `NSStatusItem` title repaint
costs **≈12 ms of CPU**. At a 3 s cadence that is 0.46–0.58 % of a core — for updating a number.
Probe cadence and repaint cadence are therefore separate, and repaints are floored at 15 s.

---

## 1. Measured floor (what the budget is derived from)

Spike-harness numbers are **provisional** — direct `exec`, throwaway app, one machine. The M1 row
is the first release-bundle measurement. M5 repeats every state three times before any figure is
published as final (`MEASUREMENTS.md`).

| Configuration | `phys_footprint` | CPU | Source |
|---|---|---|---|
| Bare `sleep 600` (OS floor) | ~1.05 MB | — | published |
| **M1 release bundle, idle** | **12.3–12.9 MB** (median 12.62) | **0.00 %** over 120 s | 6 launches; see `MEASUREMENTS.md` |
| Spike harness, idle (provisional) | 12.6–13.9 MB | 0.03–0.08 % | 9 runs |
| … with the menu open | 20–21 MB | ≤1 % while open | measured |
| … armed, probe only, no repaint | 12.7 MB | 0.04–0.06 % | measured |
| … armed, probe + 3 s repaint | 13.9 MB | 0.46–0.58 % | measured |
| RSS for the same process | 50–80 MB | — | measured |

RSS is 4–6× the footprint because it counts clean shared-cache pages shared with every process.
`phys_footprint` is what Activity Monitor's memory column shows and what this budget uses.

## 2. Budget

| State | `phys_footprint` | CPU | Timer wakeups | Network | Disk |
|---|---|---|---|---|---|
| **Idle** — Gaming Mode off (default) | **≤ 14 MB** | **≤ 0.10 %** (Activity Monitor: 0.0) | **0** | **0** | 0 |
| **Armed** — on, menu closed, 5 s probe / 30 s repaint (latency monitoring **off by default**) | **≤ 15 MB** | **≤ 0.15 %** | ≤ 0.2/s | one 64 B echo / 5 s | 0 |
| **Menu open** — transient | **≤ 26 MB** peak | ≤ 1 % while open | +2 | 0 extra | 0 |
| **Startup** — warm launch → status item | — | ≤ 30 ms CPU, one-off | — | 0 | 0 |
| **Startup latency (warm)** | — | — | — | — | ≤ 150 ms |
| **Startup latency (first launch after install)** | — | — | — | — | ≤ 800 ms, documented |
| **8 h soak** | growth ≤ 2 MB | flat | flat | flat | 0 |

### 2b. Wakeup accounting — probe vs UI refresh, never one number

| State | App-created timers | Probe wakeups (network I/O) | UI refresh wakeups |
|---|---|---|---|
| **M1 / Gaming Mode off** | **0** | **0** | **0** |
| Armed, icon-only (`Latency monitoring` off — **shipped default**) | 0 | 0 | 0 |
| Armed, numeric title (latency monitoring on) | 1 @ 5 s | 0.2/s | ≤ 0.033/s (1 / 30 s) |
| Menu open | 1 @ 5 s | 0.2/s | 0 (the menu covers the item) |

Measured: armed with the numeric title and a 5 s cadence, **0.11 %** over 120 s (3 paints +
~24 probes); the shipped default (latency off) measures **0.02 %** and 12.00 MB. The 15 s repaint
floor was tried first and measured **0.21 %** at a 3 s cadence, so rung 1 of §6 (30 s) is what
ships.

A **probe wakeup** is our timer firing to send an ICMP echo and read the reply: unavoidable if
latency is shown, and the only reason a timer exists. A **UI refresh** is a status-item repaint,
measured at ≈12 ms each; it is floored at 15 s and is zero in the icon-only default. They are
reported separately because adding them together hides which one is expensive.

M1 measures **0 of both** — it creates no timer, dispatch source or run-loop source at all.

### 2c. Where the idle footprint actually goes (measured)

| Component | Cost | Can we remove it? |
|---|---|---|
| **Our code and data** | `__DATA` 2,280 B | already nothing |
| The SF Symbol icon | 0.46–0.69 MB | only by removing the icon — rejected |
| AppKit/Foundation/CG/Swift runtime | ~11.9 MB | no; it is the app |
| First menu open | **+7.5 MB, permanent** | only by abandoning `NSMenu` (a panel measured 18 MB, a popover 25 MB) |

So the idle floor is the framework, and the only sizeable number we control is the icon. The menu
ratchet means a long-lived session that has opened the menu sits near **20 MB**, which is why the
menu-open budget below is 26 MB and not 16 MB.

Measured basis: idle 12.92 MB at 41 s; armed-cached 13.59 MB / 0.49 % at 3 s repaint; startup
109.6–138.0 ms warm, 793 ms first-run; menu open +7–8 MB.

## 3. The cost model (why the settings are what they are)

| Work | Measured cost | Frequency | Share of one core |
|---|---|---|---|
| `NSStatusItem` title repaint | **≈12 ms** | floored at 1 / 30 s | **≈0.04 %** |
| ICMP round trip (send, `poll`, parse) | ~1.7 ms incl. wakeup | 1 / 5 s | ≈0.02 % |
| `host_statistics64` CPU diff | ~5 µs | only while the menu is open | ~0 |
| Process scan (~600 pids) | 3–6 ms | only while the menu is open | ~0.2 % **while open** |
| AX label update | ~0 (within noise) | with repaint | ~0 |
| **Idle total** | — | — | **0.03–0.08 %** |

Rules that fall out of the table:

1. **No timer exists when Gaming Mode is off.** `MonitoringPlan` returns an empty plan in `OFF`,
   and a unit test asserts it.
2. **Probe ≠ repaint.** Probes run at the configured cadence; the menu bar repaints at most once
   per 15 s, and not at all while the menu is open (it is covered by the menu).
3. **Paint only on change.** `TitleGate` combines "string differs" with "≥15 s since last paint";
   the first paint after arming is immediate so the user sees something.
4. **Sample only what is displayed.** CPU, pressure, process list: menu open only.
5. **Resolve once.** Per-probe `getaddrinfo` measured **+8 MB and 42× the CPU**; the address is
   cached for 5 min and re-resolved only after 3 consecutive failures.
6. **Fixed-width status item.** Fixed 74 pt measured ~20 % cheaper than `.variableLength`, and it
   stops the menu bar relayouting around us.

Banned because each would dwarf the app: `TimelineView`, animation timers, `NSMenu` custom views,
a `ping` subprocess, an update check, analytics, a reachability poller, per-probe DNS.

## 4. Measurement protocol (repeatable, no root)

```bash
# footprint — the budgeted number (own process, no sudo)
footprint -p "$(pgrep -x GameMode)"

# exact CPU share over a window, and footprint, from a helper we already have
# (rusage ticks -> seconds via mach_timebase_info; 41.6667 ns/tick)
ps -o time= -p "$PID"; sleep 300; ps -o time= -p "$PID"

# second-sample CPU % if a percentage is wanted
top -l 2 -pid "$PID" -stats pid,cpu,mem,command | tail -3

# growth / leaks
sample "$PID" 5 -file /tmp/gamemode-sample.txt

# timer wakeups: Activity Monitor → View → Columns → "Idle Wake Ups"
# (timerfires needs root; do not add sudo to the workflow)
```

Rules for any number published in the README:
- discard the first 60 s (lazy framework init);
- 3 runs, ≥ 5 min each, report the spread and the load average;
- state whether the menu was open;
- state the macOS build (27.2.1, 26B131) and whether the launch was `exec` or LaunchServices;
- prefer `phys_footprint`; if RSS is quoted, label it and explain the difference.

`powermetrics` and `dtrace` are root-only on Apple Silicon and are not part of the workflow.
`xctrace` needs Xcode, which is not installed; optional, not required for these gates.

## 5. Regression gates per milestone

| Milestone | Gate |
|---|---|
| M1 | idle ≤ 14 MB, ≤ 0.10 % CPU, 0 wakeups; warm startup ≤ 150 ms — **met**: 12.00 MB, 0.00 %, 0 timers, 132 ms (`MEASUREMENTS.md`) |
| M2 | latency within ±2 ms of `/sbin/ping -c 5` mean on a quiet network; armed ≤ 15 MB / ≤ 0.15 % — **met**: 1.9 ms on interleaved medians; 13.36 MB / 0.11 % with latency on, 12.00 MB / 0.02 % with the shipped default (latency off) (`MEASUREMENTS.md`) |
| M3 | menu-open peak ≤ 26 MB; per-app CPU within ±20 % of `ps`; scan ≤ 8 ms — **menu peak met**: 21.81–22.23 MB (latency off), 22.59–22.79 MB (latency on); all three evidence levels verified live and downgrade correctly (world → title → launcher → not running; `Roblox running`), 2026-11-26; per-app CPU **still unverified**: no regular app was loaded, helpers excluded by design (`MEASUREMENTS.md`) |
| M4 | disable → 0 wakeups and ≤ 14 MB within 5 s; 100 open/close cycles add ≤ 2 MB — **partial**: cycles **+1.02 MB met**; armed 12.38–12.69 MB; off **11.99 MB / 0.00 %**; **after the menu has been opened once, disable leaves 20–21 MB**, not ≤ 14 MB (AppKit menu retention, `malloc_zone_pressure_relief` did not release it); wakeups unmeasurable here (`MEASUREMENTS.md`) |
| M5 | 8 h soak: growth ≤ 2 MB, flat CPU, no fd growth; startup measured via LaunchServices — startup **140.4 ms**; idle **11.99–12.13 MB / 0.00 %**, armed **12.13–12.59 MB / 0.00 %**, armed + latency **13.59–13.94 MB / 0.08 %** (3 runs each); **8 h soak not run** — a bounded soak is reported in `MEASUREMENTS.md`. Post-review icon fix re-measured armed + latency at **0.067–0.173 %, median 0.10 %** over 5 runs, from a soak-measured 0.49 % regression (`MEASUREMENTS.md`) |

## 6. If a gate is missed — cut ladder

Apply in order; stop at the first rung that clears it.

1. Repaint floor 15 s → 30 s (halves the only real cost).
2. Per-app **CPU %** → memory only; removes the second sample and halves the scan.
3. Menu-open live refresh → one snapshot per open.
4. Drop the background-app list from 5 rows to 3 (less menu layout, less scanning).
5. Scan `NSWorkspace.runningApplications` only (bundle apps) instead of every pid.
6. Icon-only status item with the number inside the menu (the lowest CPU we can offer).
7. Only if a hard 10 MB ceiling is mandated: rewrite the AppKit layer in ObjC/C. Costs the Swift
   test boundary and roughly a week; not recommended.

Never cut: the confirmation before quitting an app, "failure ≠ 0 ms", unsandboxed operation,
accessibility labels, or error messages. Never cut the game process out of the "never touch" list.

## 7. Things we will not do to look leaner

- Quote RSS as memory (it is 4–6× the footprint here).
- Quote only dirty bytes and call it footprint.
- Show a live number at 3 s repaint and hide the 0.5 % it costs.
- Show swap "used" or a "RAM used %" as pressure: measured sticky at 1110.94 M through a
  WARN → NORMAL transition, and free pages read 60–77 MB while the kernel reports NORMAL.
- Add a "memory clean" or "FPS boost" button that does nothing measurable.
