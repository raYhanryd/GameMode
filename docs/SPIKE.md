# SPIKE.md — measured evidence (2026-11-24)

Throwaway probes, run on your machine. Nothing here is shipped code; `spikes/` is disposable.
Every number below was produced on this Mac, not cited.

Environment: macOS 27.2.1 (26B131), arm64, MacBookAir10,1, 8 GB, 8 cores, uid 501.
Toolchain: Swift 6.4.2, Command Line Tools only (no Xcode). Network: Wi-Fi, load average 5.1–6.7
during the run.

## 1. Verdict summary

| # | Question | Verdict | Evidence |
|---|---|---|---|
| S1 | Can our own unprivileged binary do ICMP echo? | **YES** | §3 — `SOCK_DGRAM` socket opened as uid 501; echo replies received from a .app bundle and from a hardened-runtime signed binary |
| S1b | Does `NOTE_TRACK` work at runtime? | **NO** | §4 — registering `NOTE_FORK\|NOTE_TRACK` fails with `ENOTSUP (45)`; without `NOTE_TRACK` it registers and `NOTE_FORK` fires with `data=0` |
| S2 | Does `swift test` run Swift Testing with Command Line Tools only? | **YES** | §9 — 2 `@Test` cases ran and passed, exit 0, no Xcode |
| S3 | `proc_pid_rusage` on another same-user process? | **YES** | §5 — live Prism-shaped JVM; ticks convert to 89.75 % of a core on a busy child, matching `ps` within 0.2 % |
| S4 | Can we read a live Prism JVM's argv unprivileged? | **YES** | §2 — `argc=9`, full argv including instance path and `org.prismlauncher.EntryPoint` |
| S5 | Is the pressure sysctl readable from our code? | **YES** | §7 — values 2,2,2,2,1 over 90 s |
| S6 | Footprint of a minimal release AppKit status item? | **12.6–13.9 MB** | §6 — `footprint -p`, 4 states, 9 runs |
| — | Real cost of a status-item title repaint | **~12 ms CPU each** | §6b — isolation matrix; this is the dominant cost of the whole feature |
| — | Warm startup to visible status item | **110–138 ms** | §6c — 5 launches; first launch after a build was 793 ms |

## 2. Prism / Minecraft identification (live, not inferred)

**Your install**: one instance, folder id `Fabulously Optimized` (contains a space), display name
`Fabulously Optimized`, `InstanceType=OneSix`, components include `net.fabricmc.fabric-loader`
(Fabric 0.19.3, Minecraft 26.1.2). Prism's own launcher log contains the exact argument list it
built for a real launch, including:

```
-Xdock:name=\"Prism Launcher (Cracked): Fabulously Optimized\"
-XstartOnFirstThread -Xms1920m -Xmx6660m
-Djava.library.path=/Users/rayhan/Library/Application Support/PrismLauncher/instances/Fabulously Optimized/natives
-cp /Applications/Prism Launcher.app/Contents/MacOS/jars/NewLaunch.jar:…/fabric-loader-0.19.3.jar:…/minecraft-26.1.2-client.jar
org.prismlauncher.EntryPoint
```

Two things that would have broken a hardcoded rule:

1. **The dock-name prefix is not `"Prism Launcher: "` — it is `"Prism Launcher (Cracked): "`.**
   `LAUNCHER_DISPLAYNAME` is a build-time constant. Any strip of a fixed prefix fails here.
   Rule adopted: split on the **first `": "`**, and treat the tail as display name only if it is
   non-empty; otherwise fall back to the instance folder id.
2. **Quoting differs.** The launcher log shows literal `\"…\"` bytes around the value; the same
   value passed through a shell arrives **without** quotes. The parser must accept both,
   and must not assume the quotes are present.

**Live JVM proof.** A JVM started with the real argv shape (no game; `EntryPoint` blocks reading
its stdin script) was inspected from a separate process:

```
argc=9 uid=501
[0] …/PrismLauncher/java/azul_zulu_jre21.0.10/bin/java
[4] -Xdock:name=Prism Launcher (Cracked): Fabulously Optimized
[5] -Djava.library.path=/Users/rayhan/Library/Application Support/PrismLauncher/instances/Fabulously Optimized/natives
[6] -cp
[7] /Applications/Prism Launcher.app/Contents/MacOS/jars/NewLaunch.jar
[8] org.prismlauncher.EntryPoint
```

So the identification rule survives contact with the real thing:

- `argv.last == "org.prismlauncher.EntryPoint"` — confirmed present (it is always last).
- instance id from `-Djava.library.path` **between `/instances/` and `/natives`** — confirmed with
  a space in the id, so parse the argv element as a whole string; never split it on whitespace.
- display name from `-Xdock:name` after the first `": "` — confirmed to work on a renamed build.
- **Do not match on `-cp` contents** (Fabric/Forge/NeoForge all change it); do not match on
  `-Xmx`; do not require `net.minecraft.client.main.Main`; do not require `Prism Launcher` as a
  prefix. Loaders are invisible in the argv tail, which is why the same rule covers vanilla,
  Fabric, Forge, NeoForge and Quilt.

**Not yet proven:** the argv of a JVM with an actual Minecraft world running (the `EntryPoint`
stand-in is byte-identical in shape but not a running game), a Prism install with *Additional
Instance Dirs* (prefix differs — the rule uses the last `/instances/` occurrence, but it is
untested here), and any loader whose classpath lacks `NewLaunch.jar`. Those are M3 checks against
your real game session; they do not change the rule, only confirm it.

## 3. ICMP (the part that mattered most)

| Configuration | Socket | Echo | Notes |
|---|---|---|---|
| Unsigned CLI binary | opened, uid 501 | **replies received** after fixing the parse | first two attempts timed out, then consistent |
| Hardened-runtime, ad-hoc signed CLI | opened | **reply received**, `rtt=121.586 ms` | `flags=0x10002(adhoc,runtime)` — no entitlement needed |
| Ad-hoc signed `.app` bundle (armed mode) | opened | **replies continuously**, 7/7 ticks | this is the intended shipping configuration |
| `SOCK_RAW` | **EPERM** | — | confirms raw is properly refused; we never use it |

Two implementation facts the probes found, both of which would have produced a broken feature:

1. **`recv()` returns the IPv4 header** on a macOS `SOCK_DGRAM` ICMP socket. First byte `0x45`
   (69) is the IP version/IHL, not the ICMP type. The parser must skip `(byte0 & 0x0f) * 4` bytes
   before reading the ICMP header. Measured `ip_header=20B`.
2. **The identifier is preserved** when we set one (`sent_id=42469 reply_id=42469`), so matching
   on `type==0 && seq` is sufficient; the app ships with `id=0` (kernel-assigned) and validates
   `seq` before accepting a reply.

**Honest limitation found:** two consecutive echoes timed out, then every subsequent run
succeeded. During these measurements the same host that answered `ping` in 23 ms answered our
probe in 29–111 ms, so the Wi-Fi was demonstrably unstable at the time. This is why loss is
counted over a 20-probe window and a timeout renders `— ms` rather than `0`. The **±2 ms accuracy
gate is still unverified** — it needs a quiet network, and it is an M2 check, not a claim.

## 4. kqueue `NOTE_TRACK` — runtime matrix

```
NOTE_TRACK=1 NOTE_FORK=1073741824 NOTE_CHILD=4 NOTE_EXIT=-2147483648 ENOTSUP=45

[exitonly]         REGISTER_OK
[fork+exit]        REGISTER_OK → EVENT fflags=0x40000000 [NOTE_FORK] data=0 → timeout
[fork+track+exit]  REGISTER_FAILED errno=45 (Operation not supported) <-- ENOTSUP
```

So: the constant exists in the headers, `NOTE_FORK` and `NOTE_EXIT` work, and adding `NOTE_TRACK`
is refused by the kernel with `ENOTSUP`. `NOTE_FORK` also arrives with **`data=0`** — no child pid
— so tracking a fork would require re-scanning children after each fork event, for a feature that
can be replaced by one scan when the user enables Gaming Mode. **Auto-detection stays out of V1**,
now on measured grounds rather than a header reading.

## 5. `rusage` CPU conversion — calibrated

```
timebase=125/3 (41.6667 ns/tick)
yes-spinner, 2 s window: busy=1.795 s => 89.75% of one core
same delta read as nanoseconds: 0.0431 s => 2.15%   ← the 42× bug, demonstrated
cumulative: user=0.258s sys=2.875s = 3.133s   vs   ps -o time = 3.14s
```

`ri_user_time`/`ri_system_time` are **Mach ticks**; our conversion matches `ps` to within 0.2 %.
This is now a calibration test in M3, not an assumption.

## 6. Memory (the number the budget is built on)

`footprint -p` (`phys_footprint`), ad-hoc signed `.app`, arm64, release `-O`. These are
**spike-harness numbers and therefore provisional**; M1 measured the real release bundle at
12.00 MB idle and M5 repeats every state three times before anything is final.


| State | `phys_footprint` | RSS (for contrast) |
|---|---|---|
| Idle, t=21 s | **12.92 MB** (13,550,480 B) | 69.6 MB |
| Idle, t=41 s | 12.9 MB | 66.4 MB |
| Menu **closed** | 13 MB | — |
| Menu **open** (+0 s) | **20 MB** | — |
| Menu open (+3 s) | 21 MB | — |
| Armed, naive per-probe DNS+socket | **21.05 MB** | 80.0 MB |
| Armed, resolve-once cache | **13.59 MB** | 50.1 MB |
| Timer only, no probe, no repaint | 12.64 MB | 73.1 MB |
| Probe, no repaint | 12.74 MB | 68.7 MB |
| Probe + title repaint | 13.91 MB | 72.0 MB |
| Probe + title + AX label | 13.70 MB | 73.0 MB |

Conclusions:

- **~12.6 MB is the floor** for this shape (AppKit + Foundation + Swift + status item), which lands
  inside the 11–16 MB predicted from the literature. 5–10 MB is confirmed unreachable in Swift.
- **RSS is 4–6× the footprint** (66–80 MB) purely from shared-cache pages. Reporting RSS as "RAM"
  would be false.
- **DNS per probe costs 8 MB and 42× the CPU** (21.05 MB vs 13.59 MB). Resolve once; reuse.
- An open `NSMenu` costs **+7–8 MB**, transiently. That is the price of showing data at all, and
  it disappears when the menu closes.

## 6b. CPU per state — and the discovery that matters

All figures are the app's own CPU over a 20 s window (`proc_pid_rusage` delta), 3 s cadence:

| Configuration | CPU s / 20 s | % of one core | repaints |
|---|---|---|---|
| Timer only (no probe, no repaint) | 0.005 | **0.03 %** | 1 |
| ICMP probe, **no** title repaint | 0.008–0.012 | **0.04–0.06 %** | 0 |
| ICMP + AX label, no repaint | 0.012 | 0.06 % | 0 |
| ICMP + title repaint, variable width | 0.109–0.116 | **0.54–0.58 %** | 7 |
| ICMP + title repaint, fixed 74 pt | 0.093 | **0.46–0.47 %** | 7 |
| Armed, 30 s window (cached) | 0.146 | 0.49 % | 10 |

**A single `NSStatusItem.button.title` change costs ≈ 12 ms of CPU** ((0.102 − 0.012) / 7 = 12.9 ms;
(0.093 − 0.008) / 7 = 12.1 ms). Fixed width helps ~20 % but does not change the order of magnitude —
the repaint itself is the cost, exactly the `_CGXPackagesSetWindowConstraints` → WindowServer path
described in `TECHNICAL_RESEARCH.md` §7.

Consequence: **repainting the number at probe cadence would consume ~0.5 % of a core forever.**
That is unacceptable for this project, and it was invisible until measured. The design now
separates *probe cadence* (3 s) from *repaint cadence* (≥ 15 s), and offers an icon-only mode:

| Repaint floor | Projected CPU (probe still 3 s) |
|---|---|
| every 3 s | 0.46–0.58 % (rejected) |
| every 15 s | ≈ 0.04 + 12 ms/15 s = **≈ 0.12 %** |
| every 30 s | ≈ 0.08 % |
| never (icon only) | **≈ 0.04 %** |

## 6c. Startup

Exec → status item visible (`proc_pidinfo` start time → `applicationDidFinishLaunching`):
**138.0, 111.5, 115.3, 117.8, 109.6 ms** (mean 118 ms) on warm launches.
The **first launch after a fresh build was 793 ms** (dyld/paging, one-off).
Caveat: these were direct `exec` of the binary, not LaunchServices `open`, which adds its own
overhead. The real-app number must be re-measured from the bundle in M5.

## 7. Machine state is not a constant (25 s × 5 over ~100 s)

| t | pressure level | swap used | free pages | load |
|---|---|---|---|---|
| 19:29:36 | 2 (WARN) | 1110.94 M | 4088 | 6.70 |
| 19:30:01 | 2 | 1110.94 M | 4046 | 6.43 |
| 19:30:26 | 2 | 1110.94 M | 3957 | 5.62 |
| 19:30:51 | 2 | 1110.94 M | 3753 | 5.37 |
| 19:31:16 | **1 (NORMAL)** | 1110.94 M | 4753 | 5.16 |

Findings that changed the UI design:

1. **The level moved WARN → NORMAL without swap moving at all.** One snapshot would have been
   wrong either way. `kern.memorystatus_vm_pressure_level` is the signal worth showing; a single
   reading is not a state.
2. **Swap "used" is sticky**: 1110.94 M across every sample, including the transition to NORMAL.
   macOS does not un-allocate swap promptly, so a stable high swap figure says nothing about the
   current moment. **Showing "Swap 1.1 GB" as if it were pressure would mislead.** Drop it.
3. **Free pages are not memory pressure either**: 60–77 MB "free" (of 8 GB) while the kernel says
   NORMAL, because the compressor holds 293,519 pages (~4.5 GB of pages stored). Any "RAM used %"
   derived from free pages would be alarmist nonsense.

Design consequence: show the **pressure level**, sampled when the menu opens, with a `—` state when
unavailable. Do not show swap, a percentage, or a "free RAM" figure.

## 8. Test tooling (S2) — Command Line Tools only

```
Build complete! (22.86 secs)
◇ Test run started.  Testing Library Version: 2403
✔ Test detectsPrismEntryPoint() passed after 0.001 seconds.
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
SWIFT_TEST_EXIT=0
```

`swift test` does run on the CLT install (Swift 6.4.2, target `arm64e-apple-macos14.0`,
`Testing.framework` present even though `XCTest` is not). But when it *recompiles* a test target it
intermittently fails to resolve the Testing macro plugin:

```
error: external macro implementation type 'TestingMacros.TestDeclarationMacro' could not be found
for macro 'Test'; plugin for module 'TestingMacros' not found
```

Measured during M1: **5 failures in 11 invocations with no source change**, including three
consecutive failures. `swift build --build-tests` then `swift test --skip-build` lowers the rate but
does not remove it, so a retry loop cannot make the TDD loop trustworthy.

**Decision:** tests are plain asserts in an executable target (`Tests/CoreTests`, run by
`scripts/test.sh` → `swift run CoreTests`). No macro, no plugin server, no Xcode. The harness exits
non-zero on failure, and `--self-check` deliberately fails one check so a green run is provably
meaningful. Two temporary source mutations (forced symbol, no-op setter) were each caught by the
expected test. Instruments/`xctrace` would still need Xcode, and nothing in the plan requires them.

## 9. Still unproven (carried into M2–M5)

| Item | Why it matters | When |
|---|---|---|
| ICMP accuracy ±2 ms vs `ping` on a quiet network (the sample here was noisy) | latency gate | M2 |
| Live **running** Minecraft (world loaded), not an `EntryPoint` stand-in | identification completeness | M3 |
| Additional Instance Dirs / other loader layouts | path parsing edge | M3 |
| Roblox running (its argv/path on this install) | second game | M3 |
| Menu-open footprint with the full 5-app list | peak memory gate | M3 |
| 8 h soak, fd and footprint growth | leak gate | M5 |
| LaunchServices `open` startup path | startup gate honesty | M5 |
| Whether `terminate()` prompts for Automation | now moot for games (cut); still relevant if a background-app quit is added | M4 |
