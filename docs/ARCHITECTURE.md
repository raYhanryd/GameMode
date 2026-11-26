# ARCHITECTURE.md

Design for a native, non-sandboxed macOS agent app: one `NSStatusItem`, one `NSMenu`, one
serial probe queue, zero timers when Gaming Mode is off. Swift + AppKit only. No third-party
dependencies. Deployment target macOS 14, built arm64.

The governing idea: **sample only what is on screen, only while it is on screen.** A menu bar
number needs a latency probe; a menu that is closed needs nothing.

---

## 1. Shape

```
GameMode.app                       (hand-assembled bundle, LSUIElement = 1)
└── Contents/MacOS/GameMode        (SwiftPM executable, arm64)
    GameModeCore                   pure logic, imports Foundation only — fully unit-tested
    GameModeApp                    AppKit: status item, menu, timers, syscalls
Tests/CoreTests                    assert harness, `swift run CoreTests` (SPIKE.md §8)
scripts/build-app.sh               swift build -c release + Info.plist + codesign
```

`GameModeCore` may not `import AppKit`. That boundary is what makes the interesting logic
(argv classification, tick math, checksum, statistics, title formatting, state machine)
testable with no UI, no screen and no privileges.

### Files

| File | Target | Responsibility | ~lines |
|---|---|---|---|
| `ProcessSnapshot.swift` | Core | `struct ProcessSnapshot { pid, path, argv, translated }` | 20 |
| `GameClassifier.swift` | Core | snapshot list → detected games (rules in §4) | 70 |
| `PrismLaunchArgs.swift` | Core | instance id + display name from argv | 40 |
| `ProcUsage.swift` | Core | tick→seconds, CPU % from two samples, footprint formatting | 45 |
| `SystemCPU.swift` | Core | `host_cpu_load_info` diff, wrap-safe | 35 |
| `Latency.swift` | Core | ICMP checksum, reply validation, ring-buffer stats | 90 |
| `Pressure.swift` | Core | sysctl level → enum; thermal → label; swap parse | 45 |
| `StatusTitle.swift` | Core | title text + change gate + 15 s repaint floor; accessibility string | 55 |
| `MonitoringPlan.swift` | Core | state machine: which probes run in which state | 40 |
| `Settings.swift` | Core | UserDefaults keys, defaults, validation | 50 |
| `main.swift` | App | `NSApplication`, `.accessory` policy, run loop | 20 |
| `AppDelegate.swift` | App | status item, menu, lifecycle, notifications, wiring | 160 |
| `SystemProbe.swift` | App | the syscalls: CPU, pressure, swap, process scan, rusage | 130 |
| `ICMPProbe.swift` | App | BSD socket, `poll`, RTT in ns | 90 |
| `MenuBuilder.swift` | App | fixed `NSMenu`, updates item titles on open | 110 |
| `Actions.swift` | App | confirm + terminate/`SIGTERM`, target editor, toggles | 110 |

Roughly **1,100 lines** including tests. If it grows past ~1,400, something unrequested has
crept in.

## 2. Threading model

- **Main thread:** all AppKit, the status item, the menu, user actions. Never blocked.
- **One serial utility queue** (`DispatchQueue(label: "gamemode.probe", qos: .utility)`):
  timers, syscall sampling, the ICMP round trip (which blocks in `poll` for ≤ 1 s).
- Results are packed into an immutable `Snapshot` value and handed back with
  `DispatchQueue.main.async`. No shared mutable state, no locks.
- **GCD only.** No `async/await`, no actors, no Combine: one timer and one socket do not
  justify a second concurrency runtime.

## 3. Sampling state machine

```
        enable Gaming Mode                  first sample ready
OFF ──────────────────────────► SCANNING ─────────────────────► ARMED
 ▲                                  │                              │
 └──────────── disable ─────────────┴──── disable ─────────────────┘
```

| State | Timers | Probes per period | What runs |
|---|---|---|---|
| `OFF` (default) | **none** | 0 | Nothing. No timers, no sockets, no file reads. Menu bar shows a static template icon. |
| `SCANNING` | none (one-shot) | 1 | Enumerate processes, classify games, sample CPU ticks once. 5–20 ms, once. |
| `ARMED`, menu closed | 1 timer, interval *N* (default 3 s, leeway 300 ms) | 1 ICMP echo; repaint floored at 1 / 15 s, none while the menu is open | Latency only — the number the collapsed menu bar displays. **No process scan, no CPU sampling.** |
| `ARMED`, menu open | same timer + 1 follow-up at +1 s | as above + 2 pose samples | Adds: system CPU (two ticks), memory pressure, thermal, process scan ×2 → per-app CPU %. Runs on its **own serial queue**: it sleeps 1 s between poses, and on the probe queue that delay pushed probes past their 1 s timeout (measured — a false "no reply"). Stops when the menu closes. No swap figure is read or shown. |

`MonitoringPlan` is a pure function `(gamingMode, networkEnabled, menuOpen) -> Plan`, so the
"no timer when off" rule is a unit test, not a comment.

Why this is the cheap shape: Apple's own guidance is that **cadence matters more than leeway**
(one measured monitor went 9.5 → 0.8 wakeups/s going from 1 s to 10 s). At 3 s with 10 %
leeway we ask the kernel to wake us ~0.33×/s, and only when the user has explicitly asked for
Gaming Mode.

**Measured, and not what was assumed** (`SPIKE.md` §6b): the ICMP probe itself is cheap —
0.04–0.06 % of a core — but one `NSStatusItem` title repaint costs **≈12 ms of CPU**. Repainting
at probe cadence measured 0.46–0.58 %, which is unacceptable for this project. `TitleGate`
therefore requires *both* a changed string *and* ≥ 15 s since the last paint (≈0.12 % armed),
skips repaints while the menu is open (the menu covers the item), and paints immediately once
when Gaming Mode is enabled so the user sees a value at once.

Deliberate choice: **no automatic game-start detection in V1** (TECHNICAL_RESEARCH §8). The
scan runs when the user flips Gaming Mode, opens the menu, or hits Refresh — moments when they
are already looking at the app. This removes the only reason to poll in the background and is
the single largest CPU saving in the design. It also makes detection *more* accurate: we
inspect a live snapshot instead of racing a launch event.

## 4. Game identification (`GameClassifier`)

Input: `[ProcessSnapshot]` (pid, executable path, argv, `P_TRANSLATED`). Output: zero, one or
two `DetectedGame` values.

```
Roblox        path hasSuffix "/Contents/MacOS/RobloxPlayer"
              && !path.contains("RobloxStudio")
              && !path.contains("Installer")
              → kind .roblox, displayName "Roblox"

Minecraft     basename(path) == "java"
              && argv.last == "org.prismlauncher.EntryPoint"
              → kind .minecraft
                instanceID   = component after last "/instances/" and before "/natives"
                               in the arg starting "-Djava.library.path="
                displayName  = text after the FIRST ": " in the "-Xdock:name=" element
                               (quotes may be literal bytes or absent; the launcher's own
                               display name is a build constant — this machine's build says
                               "Prism Launcher (Cracked)") → fall back to instanceID if empty
                translated   = P_TRANSLATED   (warn: JVM is x86_64 under Rosetta)
```

- Nothing else is recognised. A vanilla-launcher JVM (`net.minecraft.client.main.Main`), a
  CurseForge/ATLauncher JVM, Roblox Studio and every helper process classify as `.none`.
- If two Minecraft JVMs are alive, pick the one with the largest cumulative CPU time and show
  `Minecraft (2 running)`. No aggregation, no guessing which is in front.
- If a Roblox update is mid-flight (two `RobloxPlayer` processes briefly), the same
  highest-CPU rule applies. We never report a game that is not running.
- `displayName` is best-effort: Prism only emits `-Xdock:name` on macOS, and older versions
  quote differently. `instanceID` is authoritative; the row falls back to it.

### Evidence levels — three facts, never merged

| Level | What is true | What may be said |
|---|---|---|
| `launcherRunning` | Prism's own process exists | "Prism Launcher is running" — never "Minecraft is playing" |
| `gameJvmStarted` | a JVM's argv ends in `org.prismlauncher.EntryPoint` | "Minecraft started" — the JVM exists, nothing more |
| `worldLoaded` | M3 must define and test a positive check | "Minecraft playing" — the *only* wording that implies gameplay |

`org.prismlauncher.EntryPoint` is evidence of level 2, not level 3: Prism's launcher part starts
and can still fail (bad Java, missing assets, a mod crash) before a world exists.

**Level 3 in M3** streams `<instance>/minecraft/logs/latest.log` (or `.minecraft/logs/`, whichever
the instance uses — measured: `minecraft/`) in 256 KB chunks and keeps the last state of two marker
families: `Preparing spawn area:`, `Time elapsed:`, `Loaded <n> advancements` (n > 0) or
`joined the game` set it, and a later real `Stopping worker threads` clears it. A stop only counts
when the next **four** lines contain no `Started <n> worker threads`: that pair is a resource-pack
reload or a portal dimension change, both of which happen inside the world (measured: 554 of 761
stops across this Mac's 68 session logs — 552 adjacent, 2 with voicechat lines between — while
every real leave followed by a restart waits at least eight lines; the naive rule under-reported
play time by 5.58 h). A fixed tail is
not enough — this session's log was 132 KB after half an hour of chat. The log must also be newer
than this JVM's start time, so an earlier session cannot claim the current game is playing. Nothing
is written inside the game's folder. Verified against all 68 past session logs and the live marker
shapes; a live flip in the open menu has not been observed yet.

## 5. Two money-critical rules

### "Not running" is a state, not a failure to hide
Every detector returns `.notRunning` with no error, `.detected(…)`, or `.error(reason)`.
UI text: `Minecraft — not running` / `Minecraft — 1.21.1_online` / `Game detection
unavailable: <reason>`. Never render an empty section that implies "nothing is heavy".

### A failed probe is not 0 ms
`ProbeOutcome` is `.success(rttms)` or `.failure(.timeout | .unresolved | .socket(Int32) |
.badReply)`. The menu names the one that happened ("no reply within 1 s", "can't resolve <host>",
"socket error 61: Connection refused", "unexpected reply") — the reasons are never merged.
Latency stats hold only `.success` values; loss is `failures / attempts` over the ring buffer.
The menu bar renders `— ms` on failure, and the accessibility label says "no response". There
is no code path that turns a timeout into `0`.

## 6. Network probe (`ICMPProbe`)

```
resolve once                getaddrinfo(AF_INET, SOCK_DGRAM, ai_protocol 0), cache sockaddr
                            (TTL 5 min, re-resolve after 3 consecutive failures)
                            measured: per-probe DNS cost +8 MB and 42x the CPU
socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP); connect() to the cached sockaddr
build echo: type 8, code 0, id 0 (kernel assigns), seq++, 8-byte payload, checksum
t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
send(fd, 16 B)
poll(POLLIN, timeout 1000 ms)
recv → **skip the IPv4 header if present** ((b[0] & 0x0f) * 4 — macOS includes it, measured
       20 B), then validate type == 0 && seq matches; reject short/stale replies
t1 = …
rtt = t1 - t0
```

- On `EPERM`/`EACCES` from `socket()`: switch once to TCP mode (`connect()` to
  `target:443` or a user port, timed with the same monotonic clock) and **label the menu row
  "TCP connect"**. Never "ping".
- **Off by default.** A round trip to one host says nothing about a game server's location, so
  latency monitoring is opt-in; when it is off, Gaming Mode creates no timer and no socket. Default
  cadence when on: 5 s (1/2/5/10/30 in the menu).
- IPv4 only in V1. An AAAA-only host reports `unresolved` with a clear message. (Stated
  limitation, not a silent failure.)
- `SOCK_RAW` is refused for a normal user (`EPERM`, measured) and is never attempted; only
  `SOCK_DGRAM` is used.
- One probe per tick, serial. Timeout 1 s, so a dead target cannot stack probes.
- Ring buffer of the last 20 outcomes: min / avg / max / loss. Fixed size, no growth, no
  history on disk.

Honesty text (shown in the menu, once): *"Round-trip to your chosen host. This is not your
game server's latency."*

## 7. Process sampling and the background-app list

Only while the menu is open (or during `SCANNING`):

1. `sysctl(KERN_PROC, KERN_PROC_ALL)` → pids.
2. For each pid: `proc_pidpath`, `KERN_PROCARGS2`, `PROC_PIDT_SHORTBSDINFO` (`P_TRANSLATED`),
   `proc_pid_rusage(RUSAGE_INFO_V4)`.
3. Filter to **regular foreground apps**: bundle path under `/Applications` or `~/Applications`
   **and** `NSRunningApplication(processIdentifier:)` with `activationPolicy == .regular`, which
   excludes `WindowServer`, `mds`, launch daemons and XPC helpers without a blocklist by name.
   Measured: a path-only filter listed `Freebuff Helper (Renderer)` and Firefox's
   `plugin-container` as apps, so the activation policy is the authority and
   `/Contents/Frameworks/` plus `/XPCServices/` are rejected outright.
4. Exclude the detected game, our own pid, anything in the user's hidden set.
5. Sort by CPU % desc (ties: footprint desc), keep **top 5**.

CPU % requires two samples: `Δ(ri_user_time + ri_system_time) / Δt`, ticks converted through
`mach_timebase_info`. First sample shown as `—`, refined at +1 s. Memory is
`ri_phys_footprint` (bytes) — the same ledger Activity Monitor shows, not RSS.

Reason strings are generated from the measurement, never invented:
`"using 1.8 GB — on an 8 GB Mac this raises memory pressure"`,
`"using 42% of one core"`. Both are facts about that process. No predicted FPS claim, ever.

Actions per row (a submenu on the row, three fixed items per row): **Quit…** (confirm dialog
naming the app, its CPU and its footprint → `NSRunningApplication.terminate()` if the pid has one,
else `kill(pid, SIGTERM)`); **one** check five seconds later, and if it is still alive the alert says
"didn't quit — quit it from its own menu"), **Hide this session** (memory), **Never suggest**
(persisted). There is no process source and no polling: one check, not a watch loop. Force-quit is
not implemented at all. Reopen-after-quit is cut (spec called it optional; it costs state and gains
little).

Enabling Gaming Mode goes `off → scanning → armed`: one
check. Gaming Mode is never restored at launch — the saved toggle is cleared, so a launch always
begins `off`.
`GamingMode.transition` state machine and one process-classification scan on the sampling queue,
applied on the main thread. The scan exists to know which pids are games (a quit can never target
one) and to arm; what the rows show comes from the menu's own two-pose report, because a previous
report can be hours old. Disable is one transition from any state; a stale scan is discarded by the
state check and a `scanToken`, so a disable-then-enable never adopts the first scan's result.

## 8. Menu structure (fixed item count, rebuilt never)

`NSMenu` is created once. `menuNeedsUpdate` rewrites `title`/`isEnabled`/`state` on existing
items; item count never changes. No custom `NSView`s in menu items — that is the documented
12 MB → 70 MB leak (FB7539293) and it also defeats native keyboard/accessibility behaviour.

```
Gaming Mode                      ⌘G   [on/off]
Latency monitoring                    [on/off]
Target: 1.1.1.1…                      (NSAlert + NSTextField)
Every: 5 s ▸                          1 / 2 / 5 / 10 / 30 s
────────────────────────────
Minecraft started · 1.21.1_online     ("playing" only at level 3; "checking…" before the scan)
Roblox — not running
CPU 18 % · Memory WARN · Thermal Fair (macOS reports)   (· Low Power Mode when on)
────────────────────────────
Heavy background apps
  Google Chrome · 42% of a core · 1.8 GB   ▸ Quit… / Hide this session / Never suggest
────────────────────────────
Re-probe latency
Quit GameMode                    ⌘Q
```

The four controls above the first separator (Gaming Mode, latency, target, cadence) are always
present; the sections below it appear only while Gaming Mode is on, so the off state is those four
plus Refresh and Quit. That keeps the common case cheap to build and read.

The game row shows the instance name whenever a game JVM exists and the Rosetta note only when
`P_TRANSLATED`. **Every measured row belongs to this open**: on open the game rows say
"checking…", and the system row, apps header and app rows stay hidden until the two-pose report for
this open lands. Nothing a previous open measured is repeated as if it were current, and "not
running" is never claimed before a measurement. Low Power Mode is named only when macOS reports it
on.

## 9. Status item

- `NSStatusItem` `.variableLength`; image is a template SF Symbol (~16 pt, `NSImage` created
  once and reused) when there is no number; text title when monitoring is on. Three symbol states,
  each image cached: idle `gamecontroller`, armed `gamecontroller.fill`, and
  `exclamationmark.triangle.fill` when armed **and** the last probe failed. No animation.
- Title: `"● 23 ms"` (dot = Gaming Mode on) / `"23 ms"` / `"— ms"` on failure. Formatted with
  `%3ld` so digits keep a stable width, monospaced-digit system font set **once**.
- **M1 shipped icon-only; M2 shows the number.** With monitoring off the item is the icon alone,
  so the idle state still repaints nothing. Armed, the title is `● 23 ms` / `● — ms` through
  `TitleGate`: a changed string **and** ≥30 s since the last paint, never while the menu is open.
  The floor is 30 s because 15 s measured 0.21 % of a core against a 0.15 % budget
  (`PERFORMANCE_BUDGET.md` §6 rung 1). The item's width is fixed at 74 pt while a title is shown,
  so the menu bar never relayouts around us.
- Accessibility: `button.setAccessibilityLabel("Gaming Mode on, latency 23 milliseconds")`,
  updated with the same gate.
- No animation, no drawing loop, no `TimelineView`, no redraw timer.

## 10. Settings, files, permissions

| Stored | Where | Written when |
|---|---|---|
| `gamingMode`, `networkEnabled`, `target`, `interval`, `neverSuggest[]`, `hiddenThisSession[]` (memory only) | `UserDefaults` (standard suite) | only on an explicit user action |

No database, no log file, no cache directory, no history, no analytics, no network calls other
than the user's own probe target. Nothing leaves the machine.

Permissions requested: **none**. No root, no Accessibility, no Full Disk Access, no Network
Extension, no kernel extension, no privileged helper, no login item (launch-at-login is out of
V1; `SMAppService.mainApp` is the one-line answer later if wanted).

## 11. Error handling

| Failure | Behaviour |
|---|---|
| `socket()` EPERM/EACCES | one-time switch to TCP mode; menu labels the measurement "TCP connect" |
| target unresolvable | `— ms`, row says "can't resolve <target>"; resolve retried on next tick (max once/3 s) |
| probe timeout | counted as loss; displayed as `— ms`; never 0 |
| `proc_pid_rusage` EPERM on a pid | that row shows memory `—`; other pids unaffected |
| a pid exits mid-scan | skip it (ESRCH); the scan never aborts |
| pressure sysctl unavailable | show "Unavailable"; CPU/thermal sections still work |
| thermal notification missing | value read on menu open; UI still correct |
| quit doesn't take effect | message after 5 s; no escalation |
| unexpected exception in one probe | that feature shows an error string; the app keeps running |

Every probe is individually failable and every failure has a sentence, per spec §8.

## 12. Deliberately excluded (and why)

| Excluded | Reason |
|---|---|
| Automatic game-start detection | `NOTE_TRACK` fails with `ENOTSUP` at runtime here, `NOTE_FORK` delivers no child pid (measured); needs a fork-rescan for a convenience (§3) |
| SwiftUI / `MenuBarExtra` | 3–4× footprint, live scene graph, documented CPU bugs (§6 of research) |
| FPS measurement / overlay | not in scope; requires injection or ScreenCaptureKit and would be a lie on top |
| GPU monitoring | no unprivileged API; `powermetrics` requires root |
| Persistent history / charts | spec says none; a database would dwarf the app's own footprint |
| Launch at login | not requested; one API call if it ever is |
| Other games, vanilla/CurseForge launchers | user restricted V1 to Prism Minecraft + Roblox |
| Quitting **a game** (Minecraft or Roblox) | removed from V1: a signal is not the same as the game saving, and a lost world is not worth any convenience. The utility never sends a signal to a game process. |
| Force quit / auto-kill of any app | spec forbids; confirmation + graceful signal only, for background apps alone |
| Reopen closed apps | optional in spec, adds state for little value |
| `ping` subprocess | fork/exec + MBs of peak memory for something a 90-line socket does |
| Network reachability framework | deprecated in 14.4; probe outcomes already tell us the state |
| IPv6 probes | doubles the socket code; documented limitation |
