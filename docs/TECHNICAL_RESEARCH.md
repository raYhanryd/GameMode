# TECHNICAL_RESEARCH.md

Findings that constrain the design. Every claim is marked **VERIFIED** (primary source or
measured on this machine), **SECONDARY** (credible third-party measurement), or **OPEN**
(must be proven in Milestone 0 before code is committed to it).

This file exists to stop the plan from resting on plausible-sounding assumptions. Three of
the assumptions in the original spec turned out to be wrong or unaffordable; they are called
out below.

---

## 0. This machine (measured, 2026-11-24)

| Fact | Value | How |
|---|---|---|
| macOS | 27.2.1 (build 26B131) | `sw_vers` |
| Arch | arm64 | `uname -m` |
| Model / RAM / cores | MacBookAir10,1 (M1) / 8 GB / 8 | `sysctl hw.model hw.memsize hw.ncpu` |
| Xcode | **not installed** — `/Library/Developer/CommandLineTools` only | `xcodebuild -version` fails |
| Swift | 6.4.2, target `arm64-apple-macosx27.2.0` | `swift --version` |
| Swift Testing | `/Library/Developer/CommandLineTools/Library/Developer/Frameworks/Testing.framework` present | `find` |
| XCTest | **absent** from CLT (only private `XCTestSupport.tbd` in the SDK) | `find` |
| Memory pressure right now | `kern.memorystatus_vm_pressure_level = 2` (**WARN**) | `sysctl` |
| Swap right now | 933.12 M used of 2048.00 M | `sysctl vm.swapusage` |
| Prism Launcher | installed at `/Applications/Prism Launcher.app`, data at `~/Library/Application Support/PrismLauncher` | existence check |
| Roblox | installed at `/Applications/Roblox.app` | existence check |

The pressure/swap readings matter: **this 8 GB machine is already under memory warning with
swap in use before the utility is even installed.** Any footprint we add is taken from a
constrained pool, and `phys_footprint` (not RSS) is the number that counts.

---

## 1. Unprivileged ICMP is available — use it (VERIFIED)

- `icmp(4)`: *"ICMP sockets can be opened with the SOCK_DGRAM socket type without requiring
  root privileges."* Only `SOCK_RAW` requires root.
  <https://keith.github.io/xcode-man-pages/icmp.4.html>
- Measured here: `/sbin/ping -c 1 1.1.1.1` as uid 501 succeeded, `round-trip min/avg/max =
  23.019/23.019/23.019 ms`, and `/sbin/ping` is `-r-xr-xr-x root wheel` — **not setuid**.
  So the kernel allows unprivileged echo on this OS build.
- Consequence: **do not shell out to `ping`** (a subprocess costs a fork/exec + ~2–3 MB peak
  and gives you a parser to maintain). Measure in-process with a `SOCK_DGRAM` ICMP socket.
- **MEASURED (M0-S1):** an ad-hoc-signed `.app`, a hardened-runtime signed binary
  (`flags=0x10002(adhoc,runtime)`) and an unsigned CLI binary all opened the socket and received
  echo replies as uid 501; `SOCK_RAW` was refused with `EPERM`. No entitlement was needed.
  Two consecutive echoes timed out once while the same host answered `ping` in 23 ms and our probe
  in 29–111 ms, so loss accounting matters more than any accuracy claim until re-measured on a
  quiet network (`SPIKE.md` §3). **Also measured:** `recv()` returns the **IPv4 header** (20 B).
- **Measured:** the identifier is *preserved* when we set one (`sent_id=42469 reply_id=42469`);
  the app ships with `id = 0` so the kernel assigns it. Match on `type == 0 && seq` and validate
  the sequence to reject stale replies. Compute the checksum ourselves.
- **Measured:** `recv()` returns the IPv4 header on a `SOCK_DGRAM` ICMP socket — skip
  `(b[0] & 0x0f) * 4` bytes before parsing the ICMP header. Getting this wrong yields
  `type=69` (0x45) and a probe that never validates.

## 2. Per-process CPU and memory need no privileges — but no sandbox (VERIFIED)

- `proc_pid_rusage(pid, RUSAGE_INFO_V4, &info)` works for **same-uid** processes with no TCC
  prompt and no entitlement. XNU gates it with `CHECK_SAME_USER`; other users' processes give
  `EPERM`. Fields used: `ri_user_time`, `ri_system_time`, `ri_phys_footprint`.
  <https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c>
- **App Sandbox breaks it:** a signed sandboxed app measured `EPERM` on `proc_pid_rusage` for
  **679 of 679** non-self processes, while `proc_pidinfo(PROC_PIDTASKINFO)` still worked.
  <https://github.com/vscarpenter/MacHeadroom/blob/main/SANDBOX_NOTES.md>
  → **Do not enable App Sandbox.** Personal use, not Mac App Store. This is a hard design
  input, not a preference.
- `proc_pidpath` and `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)` are unprivileged for *any*
  process (`NO_CHECK_SAME_USER` in XNU).
- `sysctl(KERN_PROCARGS2, pid)` (a process's argv) is same-uid only, no TCC.
  A third-party report says macOS 27 withholds *environment* strings but still returns argv;
  we only read argv, so this is tolerated. **OPEN (M0-S4)**: confirm argv for a live Prism JVM.
- **`task_for_pid` / `task_info` are out.** They need root or a debugger entitlement, and
  `TASK_BASIC_INFO.user_time` is documented as time for *terminated* threads anyway.
  This also means we never "open" the Roblox process in any meaningful sense (see §4).

### Trap: `rusage` CPU times are Mach ticks, not nanoseconds
`ri_user_time` / `ri_system_time` are **absolute-time ticks**. On Apple Silicon the timebase
is 125/3, i.e. **41.67 ns per tick**. Treating them as nanoseconds under-reports CPU by ~42×.
Convert with `mach_timebase_info`, and prove it with a calibration test against `ps -o time`
(see PLAN.md M3). <https://developer.apple.com/documentation/kernel/rusage_info_v4>

## 3. System-wide metrics (VERIFIED / one private sysctl)

| Metric | API | Status |
|---|---|---|
| Total CPU | `host_statistics64(mach_host_self(), HOST_CPU_LOAD_INFO, …)` → `cpu_ticks[USER/SYSTEM/IDLE/NICE]` | Unprivileged, cumulative since boot → diff two samples. Counters are 32-bit and can wrap; subtract as `UInt32` (`&-`). |
| Memory pressure level | `sysctl("kern.memorystatus_vm_pressure_level")` → 1 NORMAL / 2 WARN / 4 CRITICAL | **Real and readable, but undocumented** (`CTLFLAG_MASKED`, hidden from `sysctl -a`). Apple's own `memory_pressure(8)` reads it.<br>`shortcut: private sysctl, revisit if a macOS update removes it` |
| Swap | `sysctl("vm.swapusage")` → `xsw_usage` | Documented in `sysctl(8)`; supported fallback for pressure. |
| Thermal | `ProcessInfo.thermalState` + `thermalStateDidChangeNotification` (10.10.3+) | Event-driven, no polling. |
| Low Power Mode | `ProcessInfo.isLowPowerModeEnabled` + `NSProcessInfoPowerStateDidChange` (12.0+) | Event-driven. |
| Process is Rosetta | `sysctl(KERN_PROC_PID).kp_proc.p_flag & P_TRANSLATED` | Unprivileged, world-readable. `PROC_FLAG_ROSETTA` is private; `P_TRANSLATED` is public. |

`ProcessInfo.thermalState` is a **coarse energy hint**, not a throttling sensor: one
third-party M2 Air test found `moderate` and `heavy` pressure both map to `.fair`. The UI
must therefore say "macOS reports thermal pressure: Fair", never "your Mac is throttling".

`SCNetworkReachability` is **deprecated as of macOS 14.4** ("network conditions change too
frequently for preflight reachability tests"). Do not use it. Connection status is derived
from the probes we already run — zero extra API.

## 4. Game identification — the original spec's assumption was wrong (VERIFIED)

### Minecraft via Prism Launcher
The spec assumed matching the Minecraft main class. **That cannot work.** Prism starts one
JVM whose main class is always Prism's own launcher part; the real main class is delivered on
**stdin** as a launch script and applied by reflection inside the JVM.

```cpp
args << "-Djava.library.path=" + natPath;   // …/instances/<folderID>/natives
args << "-cp"; … args << classPath.join(':');
args << "org.prismlauncher.EntryPoint";     // last argv element
```
<https://github.com/PrismLauncher/PrismLauncher/blob/develop/launcher/minecraft/launch/LauncherPartLaunch.cpp>

- `-cp` contains `…/instances/<id>/…` and `NewLaunch.jar`.
- `-Djava.library.path=…/instances/<id>/natives` where `<id>` is the **folder name**, not the
  display name (`BaseInstance::id() = QFileInfo(instanceRoot()).fileName()`).
- `-Xdock:name="…"` — **measured here as `"Prism Launcher (Cracked): Fabulously Optimized"`**: the
  prefix is a build-time constant, so stripping `"Prism Launcher: "` fails. Quoting also varies
  (literal `\"` in the launcher log, no quotes when passed through a shell). Take the text after
  the **first `": "`**; fall back to the instance folder id.
- `-Dorg.prismlauncher.launch.mainclass` is set **inside** the JVM, so it is **not in argv**.
- cwd = `…/instances/<id>/minecraft` (readable same-uid).
- Prism stays alive as the JVM's parent (parent pid = `Prism Launcher.app/Contents/MacOS/prismlauncher`).
- Fabric / Forge / NeoForge / Quilt are irrelevant to argv: the loader class is also a
  stdin value, so the argv tail is unchanged.
- Prism's own `JavaCheck` probe is a JVM too — excluded because its final argv element is not
  `org.prismlauncher.EntryPoint`.

**Detection rule:** basename(exe) == `java` **and** argv.last == `org.prismlauncher.EntryPoint`.
Instance id from the `-Djava.library.path=` element; display name from `-Xdock:name="…"`
(best-effort; strip `Prism Launcher: ` and the literal quotes).

### Roblox
- Playing client: `/Applications/Roblox.app/Contents/MacOS/RobloxPlayer`, bundle id
  `com.roblox.RobloxPlayer`, **native arm64** since v582 (July 2023).
  <https://devforum.roblox.com/t/native-support-for-apple-silicon-better-performance-and-improved-battery-life/2478678>
- A second copy can exist at `~/Library/Roblox/UnzippedBundle/RobloxPlayer.app` after an
  update, so match on the **path suffix** `/Contents/MacOS/RobloxPlayer`, not a fixed prefix.
- Must not match: `RobloxStudio`, `StudioMCP`, `RobloxPlayerInstaller`, or the menu-bar
  helper `com.roblox.RobloxPlayer.MenuBar`.
- **Anti-cheat:** all Roblox statements place Hyperion on **Windows** (and Android next);
  Roblox staff: *"Hyperion, in its current form, cannot be simply ported to other platforms."*
  On macOS the block on injection/attach is **Apple's code-signing policy**, not Roblox.
  <https://devforum.roblox.com/t/preventing-account-farming-and-exploits/3360580>
- Therefore the safe posture, which this design already satisfies: **metadata only** — pid,
  path, cumulative CPU time, footprint. No task port, no `mach_vm_read`, no `DYLD_*`, no
  re-signing, nothing written inside `/Applications/Roblox.app`. This is the same data
  Activity Monitor's `sysmond` reads.
- **OPEN:** whether an undisclosed Mac-side integrity check exists. Not detectable from the
  outside; treated as a stated risk (R4) and mitigated by the metadata-only posture.

## 5. Memory floor — 5–10 MB is not achievable in Swift + AppKit (SECONDARY, quantified)

| Measurement | AppKit `NSStatusItem` | SwiftUI `MenuBarExtra` | Source |
|---|---|---|---|
| Hello-world, settled `phys_footprint` | **15.5 MiB** | **18.3 MiB** | <https://github.com/LegendApp/framework-benchmarks> |
| Same utility rewritten | ~13 MB RSS | ~56 MB RSS | dev.to write-up |
| Menu-bar app, panel closed | 16 MB footprint / 78.8 MB RSS at the same instant | — | <https://www.notchstar.com/blog/measure-menu-bar-app-idle-cpu-memory-mac/> |
| Plain AppKit RAM monitor | ~13 MB footprint at launch | — | Medium write-up |
| Reference: `sleep 600` | **1.05 MB** footprint | — | `footprint(1)` in the same post |
| **This project's minimal status item (measured)** | **12.6–13.9 MB** footprint | — | `SPIKE.md` §6 |

What dominates: dirty `malloc`/`__DATA` from AppKit + Foundation + Swift runtime init, AutoLayout
caches, and the status item's WindowServer-side window. RSS additionally counts tens of MB of
**clean shared-cache pages** that cost the system nothing and are shared with every process —
`/bin/sleep` shows 1.1 MB RSS while mapping 224 MB of shared cache.

**Conclusion (confirmed by measurement here: 12.6–13.9 MB):** the honest floor for Swift + AppKit
is **~11–16 MB `phys_footprint`**. A 5–10 MB
claim would be measuring the wrong number (or a cold process). Only a plain C/ObjC binary
approaches 5 MB, and that trade is not worth the loss of Swift's testability here.
See PERFORMANCE_BUDGET.md for the budget derived from this.

## 6. Why SwiftUI `MenuBarExtra` is rejected (SECONDARY + OPEN)

- `MenuBarExtra` is a SwiftUI **Scene**: the SwiftUI graph is live from launch, so its cost is
  paid whether or not the menu is ever opened. (Inference from it being a scene; not documented.)
- Apple's own reply in FB13683957 confirms content `body` runs while the menu is **closed**
  when it observes a model — "it will waste a lot of system resources".
- Documented failure modes: a live `Text(date, style: .timer)` in the label → **~100% CPU and
  unbounded memory growth** (FB22359008); SwiftUI views as `NSMenuItem` custom views never
  released → **12 MB → 70 MB after one menu open** (FB7539293); an `isInserted` binding loop
  pinned an app at **~97% CPU idle**.
- No public access to the underlying `NSStatusItem`, so you cannot throttle it yourself.

## 7. Status-item updates are not free (SECONDARY, measured by others)

Each `NSStatusItem.button.title` change can walk
`setNeedsDisplayInRect:` → `NSStatusItem _windowNeedsReplicantUpdate:` →
`_CGXPackagesSetWindowConstraints` → WindowServer. In Stats' instrumentation this was
**~3.9 SkyLight calls/sec** before they bypassed it, **0.025/sec** after.
<https://github.com/exelban/stats/pull/3216>

Rules adopted: update only when the rendered string changes, monospaced digits, fixed item width,
no AutoLayout/`length` changes per update, no custom views in the menu.

**Measured in this project:** one title change costs **≈12 ms of CPU** ((0.102 − 0.012) / 7 s in
`SPIKE.md` §6b), i.e. 0.46–0.58 % of a core at a 3 s cadence. Fixed width saves ~20 %, not the
order of magnitude. The operational rule is therefore a **15 s repaint floor**, not a 1 s one.

## 8. Event-driven process watching is possible but weak (VERIFIED)

`kqueue` + `EVFILT_PROC` works unprivileged for same-uid processes, but **measured on this
macOS 27.2.1**: `NOTE_EXIT` and `NOTE_FORK|NOTE_EXIT` register, while adding `NOTE_TRACK` returns
**`ENOTSUP` (45)** — the header defines it, the kernel refuses it. `NOTE_FORK` arrives with
`data=0`, i.e. **no child pid** (radar 32589617). A knote is cleared after firing; a dead pid
gives `ESRCH`. So "watch Prism and notice the game starting" needs a rescan on every
fork event — real complexity for a feature nobody asked for. **Not in V1.** Scanning happens on
an explicit trigger (toggle, menu open, Refresh); see ARCHITECTURE.md §5.

## 9. Test tooling on this machine (measured + SECONDARY)

- **Swift Testing** is Apple's current framework, Swift 6 / Xcode 16+, and runs from
  `swift test` with no package dependency. <https://developer.apple.com/documentation/testing>
- **MEASURED (M0-S2):** `swift test` runs Swift Testing with Command Line Tools only — 2 tests
  passed, exit 0, no Xcode (two harmless `ld: search path` warnings). `Testing.framework` is
  present; `XCTest` is absent and not needed. Instruments/`xctrace` would still need Xcode and is
  optional.
- `xctrace` (Time Profiler, Leaks) ships with Xcode. Without it, verification still works via
  `footprint -p`, `ps -o time=`, `/usr/bin/top -l 2` and `sample`. `powermetrics` and `dtrace`
  are root-only on Apple Silicon and are excluded from the plan.
- Graceful quit: `NSRunningApplication.terminate()` needs **no Accessibility permission** and
  is unavailable to sandboxed apps (consistent with §2). A bare Java child has no
  `NSRunningApplication`, so fall back to `kill(pid, SIGTERM)` — same-uid, no TCC.
  Whether `terminate()` triggers an Automation prompt is **OPEN (M4 check)**.

## 10. Findings that change the spec

1. **Minecraft detection cannot match the game main class** — Prism hides it (§4). The rule is
   `org.prismlauncher.EntryPoint` + `-Djava.library.path`.
2. **5–10 MB idle RAM is not reachable in Swift + AppKit** (§5). 11–16 MB is; the budget is
   written around measured numbers, not the wish.
3. **Real ICMP is available unprivileged** (§1), so the original "TCP only, honestly labelled"
   fallback becomes the fallback rather than the plan.
4. **Sandbox must stay off** (§2) or per-process memory reads fail wholesale.
5. **SwiftUI is the expensive option here** (§6), the opposite of the usual assumption.
6. **The status-item repaint, not the probe, is the cost centre** (§7). A 3 s repaint measured
   0.46–0.58 % of a core; the ICMP probe alone measured 0.04–0.06 %. Probe cadence and paint
   cadence must be separated, and the paint floor is 15 s.
