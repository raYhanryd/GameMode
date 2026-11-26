import Foundation
@testable import GameModeCore

// swift-testing was dropped: on a Command Line Tools-only toolchain its macro plugin fails to
// resolve in ~half of all invocations (5 of 11, no source change), which makes the TDD loop
// untrustworthy. These are plain asserts with an exit code, so they always run the same way.

var failures = 0

@MainActor
func check(_ condition: Bool, _ what: String, line: UInt = #line) {
    guard !condition else { return }
    failures += 1
    FileHandle.standardError.write(Data("FAIL \(what) (line \(line))\n".utf8))
}

@MainActor
func test(_ name: String, _ body: () -> Void) {
    let before = failures
    body()
    print("\(failures == before ? "ok" : "FAIL")  \(name)")
}

func freshStore() -> UserDefaults {
    let name = "gamemode.tests.\(UUID().uuidString)"
    let store = UserDefaults(suiteName: name)!
    store.removePersistentDomain(forName: name)
    return store
}

test("defaultGamingModeIsOff") {
    check(Settings(store: freshStore()).gamingMode == false, "fresh store must read off")
}

test("gamingModePersistsAcrossInstances") {
    let store = freshStore()
    Settings(store: store).gamingMode = true
    check(Settings(store: store).gamingMode, "a new Settings over the same store must read on")
}

test("gamingModeCanBeTurnedOffAgain") {
    let store = freshStore()
    Settings(store: store).gamingMode = true
    check(Settings(store: store).gamingMode, "must read on after being set on")
    Settings(store: store).gamingMode = false
    check(Settings(store: store).gamingMode == false, "must read off after being set off")
}

test("offUsesOutlineSymbol") {
    check(StatusPresentation.symbolName(forGamingMode: false) == "gamecontroller", "off symbol")
}

test("onUsesFilledSymbol") {
    check(StatusPresentation.symbolName(forGamingMode: true) == "gamecontroller.fill", "on symbol")
}

test("accessibilityLabelStatesGamingModeOff") {
    check(StatusPresentation.accessibilityLabel(forGamingMode: false) == "GameMode, Gaming Mode off", "off label")
}

test("accessibilityLabelStatesGamingModeOn") {
    check(StatusPresentation.accessibilityLabel(forGamingMode: true) == "GameMode, Gaming Mode on", "on label")
}

// The icon state is what the status item compares against, so re-assigning an unchanged image
// (which repaints the item) cannot happen by accident.
test("iconStateIsIdleArmedOrWarning") {
    check(StatusPresentation.iconState(forGamingMode: false, warning: false) == .idle, "off is idle")
    check(StatusPresentation.iconState(forGamingMode: true, warning: false) == .armed, "on is armed")
    check(StatusPresentation.iconState(forGamingMode: true, warning: true) == .warning, "armed and failing warns")
    check(StatusPresentation.iconState(forGamingMode: false, warning: true) == .idle, "off never warns")
}

// A warning is a probe that is armed and failed; Gaming Mode off has nothing to warn about.
test("warningUsesTheAlertSymbolOnlyWhenArmedAndFailing") {
    check(StatusPresentation.symbolName(forGamingMode: true, warning: true) == "exclamationmark.triangle.fill", "alert icon")
    check(StatusPresentation.symbolName(forGamingMode: true, warning: false) == "gamecontroller.fill", "armed, no warning")
    check(StatusPresentation.symbolName(forGamingMode: false, warning: true) == "gamecontroller", "off has nothing to warn about")
}

// MARK: - M2: latency

func replyPacket(seq: UInt16, type: UInt8 = 0, payload: Int = 8, ipHeader: Bool) -> [UInt8] {
    var packet: [UInt8] = []
    if ipHeader {
        packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x45
        packet[3] = UInt8(20 + 8 + payload)
    }
    packet += [type, 0, 0, 0, 0, 0, UInt8(seq >> 8), UInt8(seq & 0xFF)]
    packet += [UInt8](repeating: 0xAA, count: payload)
    return packet
}

test("checksumKnownVector") {
    // RFC 1071 example: the checksum over these words is 0x220d.
    check(ICMPChecksum.compute([0x00, 0x01, 0xf2, 0x03, 0xf4, 0xf5, 0xf6, 0xf7]) == 0x220d, "known vector")
}

test("checksumOddLengthPadLastByte") {
    check(ICMPChecksum.compute([0x00, 0x01, 0x02]) == 0xfdfe, "odd length pads the final byte")
}

test("checksumOfBuiltPacketVerifies") {
    let empty = EchoRequest.build(seq: 7, payloadSize: 0)
    check(empty.count == 8, "zero payload is 8 bytes")
    check(ICMPChecksum.compute(empty) == 0, "a packet with its checksum inserted must sum to zero")
    let full = EchoRequest.build(seq: 257)
    check(full.count == 16, "default payload is 8 bytes")
    check(ICMPChecksum.compute(full) == 0, "full packet must verify")
    check(full[6] == 1 && full[7] == 1, "sequence is big-endian")
}

test("replyParsesWithIPv4Header") {
    check(EchoReply.matches(replyPacket(seq: 7, ipHeader: true), seq: 7), "macOS returns the IP header")
}

test("replyParsesWithoutIPv4Header") {
    check(EchoReply.matches(replyPacket(seq: 7, ipHeader: false), seq: 7), "header may be absent")
}

test("replyRejectsWrongType") {
    check(!EchoReply.matches(replyPacket(seq: 7, type: 8, ipHeader: true), seq: 7), "an echo request is not a reply")
}

test("replyRejectsWrongSequence") {
    check(!EchoReply.matches(replyPacket(seq: 8, ipHeader: true), seq: 7), "stale reply is not this probe")
}

test("replyRejectsTruncated") {
    check(!EchoReply.matches([], seq: 7), "empty")
    check(!EchoReply.matches(Array(replyPacket(seq: 7, ipHeader: true).prefix(10)), seq: 7), "truncated header")
    check(!EchoReply.matches([UInt8](repeating: 0, count: 7), seq: 7), "shorter than an ICMP header")
}

test("replyRejectsOversizedPayload") {
    check(!EchoReply.matches(replyPacket(seq: 7, payload: 16, ipHeader: true), seq: 7), "payload we did not send")
}

test("windowComputesStats") {
    var window = LatencyWindow()
    window.record(.success(ms: 10))
    window.record(.success(ms: 20))
    window.record(.success(ms: 30))
    check(window.attempts == 3, "attempts")
    check(window.minimum == 10, "minimum")
    check(window.maximum == 30, "maximum")
    check(window.average == 20, "average")
    check(window.latest == 30, "latest")
    check(window.loss == 0, "no loss")
}

test("windowCountsOneTimeoutInTwentyAsFivePercent") {
    var window = LatencyWindow()
    for _ in 0..<19 { window.record(.success(ms: 20)) }
    window.record(.failure(.timeout))
    check(window.loss == 0.05, "1 of 20 is 5%")
    check(window.losses == 1, "one loss")
}

test("windowExcludesTimeoutFromAverage") {
    var window = LatencyWindow()
    window.record(.success(ms: 20))
    window.record(.success(ms: 20))
    window.record(.failure(.timeout))
    check(window.average == 20, "a timeout is not a 0 ms sample")
    check(window.latest == nil, "the newest outcome failed, so there is no current latency")
}

test("emptyWindowIsNotZeroMilliseconds") {
    let window = LatencyWindow()
    check(window.latest == nil && window.average == nil, "no samples means no number")
    check(window.loss == 0, "no attempts is not loss")
    check(!LatencyText.summary(window, mode: .icmp).contains("0 ms"), "an empty window must never read 0 ms")
}

test("windowKeepsOnlyItsCapacity") {
    var window = LatencyWindow(capacity: 20)
    for index in 0..<21 { window.record(.success(ms: Double(index))) }
    check(window.attempts == 20, "capacity")
    check(window.minimum == 1, "the oldest sample drops out")
}

test("tcpModeIsLabelledConnectNotPing") {
    check(ProbeMode.tcp.label == "TCP connect", "TCP is labelled TCP connect")
    check(ProbeMode.icmp.label == "ICMP echo", "ICMP echo")
    check(!ProbeMode.tcp.label.lowercased().contains("ping"), "never call a TCP connect a ping")
}

test("targetPolicyResolvesOnceThenReuses") {
    var policy = TargetResolvePolicy()
    check(policy.needsResolve(now: 0), "nothing resolved yet")
    policy.recordResolved(now: 0)
    check(!policy.needsResolve(now: 100), "reuse within the TTL")
    check(!policy.needsResolve(now: 299), "still inside the 5 minute TTL")
    check(policy.needsResolve(now: 300), "re-resolve at the TTL")
}

test("targetPolicyInvalidatesAfterThreeFailures") {
    var policy = TargetResolvePolicy()
    policy.recordResolved(now: 0)
    policy.recordProbeFailure()
    policy.recordProbeFailure()
    check(!policy.needsResolve(now: 10), "two failures keep the address")
    policy.recordProbeFailure()
    check(policy.needsResolve(now: 10), "three consecutive failures invalidate it")
    policy.recordResolved(now: 10)
    check(!policy.needsResolve(now: 11), "a fresh resolution is valid again")
}

test("targetPolicySuccessClearsFailures") {
    var policy = TargetResolvePolicy()
    policy.recordResolved(now: 0)
    policy.recordProbeFailure()
    policy.recordProbeFailure()
    policy.recordProbeSuccess()
    policy.recordProbeFailure()
    policy.recordProbeFailure()
    check(!policy.needsResolve(now: 10), "failures must be consecutive")
}

test("planRunsNothingWhenGamingModeIsOff") {
    let plan = MonitoringPlan.make(gamingMode: false, networkEnabled: true, menuOpen: true)
    check(!plan.probeLatency && !plan.menuDetail, "off means no probe and no sampling")
    check(plan.timerCount == 0, "off means no timer")
}

test("planArmedProbesWithoutMenuDetail") {
    let plan = MonitoringPlan.make(gamingMode: true, networkEnabled: true, menuOpen: false)
    check(plan.probeLatency, "armed probes")
    check(!plan.menuDetail, "no process sampling while the menu is closed")
    check(plan.timerCount == 1, "exactly one timer")
}

test("planArmedWithoutNetworkHasNoTimer") {
    let plan = MonitoringPlan.make(gamingMode: true, networkEnabled: false, menuOpen: false)
    check(!plan.probeLatency, "latency monitoring is off")
    check(plan.timerCount == 0, "nothing to wake up for")
}

test("planMenuOpenAddsDetail") {
    let plan = MonitoringPlan.make(gamingMode: true, networkEnabled: true, menuOpen: true)
    check(plan.probeLatency && plan.menuDetail, "open menu adds the detail sampling")
}

test("statusTitleShowsDotAndNumberWhenArmed") {
    check(LatencyText.statusItemTitle(latencyMs: 23, armed: true) == "● 23 ms", "armed title")
    check(LatencyText.statusItemTitle(latencyMs: nil, armed: true) == "● — ms", "failure is a dash, not zero")
    check(LatencyText.statusItemTitle(latencyMs: 23, armed: false) == nil, "icon only when monitoring is off")
}

test("gatePaintsFirstTitleImmediately") {
    var gate = TitleGate()
    check(gate.shouldPaint("● 23 ms", now: 0, menuOpen: false), "the first title is painted at once")
}

test("gateRequiresAChangeAndThirtySeconds") {
    var gate = TitleGate()
    gate.didPaint("● 23 ms", now: 0)
    check(!gate.shouldPaint("● 23 ms", now: 20, menuOpen: false), "same string, no repaint")
    check(!gate.shouldPaint("● 31 ms", now: 29.9, menuOpen: false), "30 s floor")
    check(gate.shouldPaint("● 31 ms", now: 30, menuOpen: false), "a change at the floor repaints")
}

test("gateNeverPaintsWhileTheMenuIsOpen") {
    var gate = TitleGate()
    gate.didPaint("● 23 ms", now: 0)
    check(!gate.shouldPaint("● 31 ms", now: 100, menuOpen: true), "the menu covers the item")
}

test("gateDoesNotPaintWithoutATitle") {
    var gate = TitleGate()
    check(!gate.shouldPaint(nil, now: 100, menuOpen: false), "nothing to paint")
}

test("accessibilityStatesLatencyOrNoResponse") {
    check(LatencyText.accessibility(gamingMode: true, latencyMs: 23) == "GameMode, Gaming Mode on, latency 23 milliseconds", "latency label")
    check(LatencyText.accessibility(gamingMode: true, latencyMs: nil) == "GameMode, Gaming Mode on, no response", "failure label")
    check(LatencyText.accessibility(gamingMode: true, latencyMs: nil, armed: false) == "GameMode, Gaming Mode on", "no probe, no claim")
}

test("defaultsForNetworkTargetAndInterval") {
    let settings = Settings(store: freshStore())
    check(!settings.networkEnabled, "latency monitoring defaults off: one host says nothing about a game server")
    check(settings.target == "1.1.1.1", "default target")
    check(settings.interval == 5, "default cadence")
}

test("gamingModeNeverStartsOn") {
    let store = freshStore()
    let settings = Settings(store: store)
    settings.gamingMode = true
    check(settings.gamingMode, "the toggle holds while the session runs")

    Settings(store: store).clearGamingModeAtLaunch()
    check(!Settings(store: store).gamingMode, "a later launch starts off, not with the last toggle")
}

test("unsupportedCadenceFallsBackToDefault") {
    let store = freshStore()
    store.set(7, forKey: Settings.intervalKey)
    check(Settings(store: store).interval == 5, "a cadence the menu cannot offer is not used")
}

test("failureReasonsAreDistinct") {
    check(ProbeOutcome.failure(.timeout) != ProbeOutcome.failure(.unresolved), "a timeout is not an unresolved host")
    check(ProbeOutcome.failure(.socket(1)) != ProbeOutcome.failure(.socket(2)), "socket errors keep their errno")
    check(ProbeOutcome.failure(.timeout) != ProbeOutcome.failure(.badReply), "a bad reply is not a timeout")
}

test("windowKeepsTheReasonOfTheLatestFailure") {
    var window = LatencyWindow()
    window.record(.success(ms: 20))
    check(window.latestFailure == nil, "success has no failure reason")
    window.record(.failure(.timeout))
    check(window.latestFailure == .timeout, "timeout recorded")
    window.record(.failure(.unresolved))
    check(window.latestFailure == .unresolved, "the newest reason wins")
}

test("menuNamesTheFailureThatHappened") {
    var window = LatencyWindow()
    window.record(.failure(.timeout))
    check(LatencyText.summary(window, mode: .icmp, target: "1.1.1.1").contains("no reply within 1 s"), "timeout is named")
    window.record(.failure(.unresolved))
    check(
        LatencyText.summary(window, mode: .icmp, target: "nope.invalid").contains("can't resolve nope.invalid"),
        "unresolved names the host"
    )
    window.record(.failure(.socket(61)))
    check(LatencyText.summary(window, mode: .icmp).contains("socket error 61"), "socket failure names the errno")
    window.record(.failure(.badReply))
    check(LatencyText.summary(window, mode: .icmp).contains("unexpected reply"), "a bad reply is named")
}

test("successfulSummaryStillReportsLoss") {
    var window = LatencyWindow()
    window.record(.success(ms: 20))
    window.record(.failure(.timeout))
    window.record(.success(ms: 30))
    let line = LatencyText.summary(window, mode: .icmp, target: "1.1.1.1")
    check(line.contains("30 ms"), "the newest successful latency")
    check(line.contains("ICMP echo · 1.1.1.1"), "the row names the host it measured")
    check(line.contains("loss 33%"), "loss is still reported")
    check(!line.contains("no reply"), "no failure reason when the newest probe succeeded")
}

test("blankTargetFallsBackToDefault") {
    let store = freshStore()
    store.set("   ", forKey: Settings.targetKey)
    check(Settings(store: store).target == "1.1.1.1", "blank target is not a target")
}

test("targetAndCadencePersist") {
    let store = freshStore()
    let settings = Settings(store: store)
    settings.target = " 8.8.8.8 "
    settings.interval = 10
    let reloaded = Settings(store: store)
    check(reloaded.target == "8.8.8.8", "target is trimmed and persisted")
    check(reloaded.interval == 10, "cadence persists")
}

// MARK: - M3: monitoring on demand

func javaSnapshot(pid: Int32, instance: String = "Fabulously Optimized", cpu: Double = 1, dock: String? = "Prism Launcher (Cracked): Fabulously Optimized") -> ProcessSnapshot {
    var argv = ["/Users/rayhan/Library/Application Support/PrismLauncher/java/azul_zulu_jre21/bin/java"]
    if let dock { argv.append("-Xdock:name=\(dock)") }
    argv += [
        "-XstartOnFirstThread",
        "-Xms1920m",
        "-Xmx6660m",
        "-Djava.library.path=/Users/rayhan/Library/Application Support/PrismLauncher/instances/\(instance)/natives",
        "-cp",
        "/Applications/Prism Launcher.app/Contents/MacOS/jars/NewLaunch.jar",
        "org.prismlauncher.EntryPoint",
    ]
    return ProcessSnapshot(pid: pid, path: argv[0], argv: argv, cpuSeconds: cpu)
}

test("machTicksConvertToSeconds") {
    check(ProcUsage.ticksToSeconds(24_000_000, numer: 125, denom: 3) == 1.0, "24M ticks at 125/3 ns is 1 s")
    check(ProcUsage.ticksToSeconds(0, numer: 125, denom: 3) == 0, "zero ticks")
    check(ProcUsage.ticksToSeconds(24_000_000, numer: 125, denom: 0) == 0, "a zero timebase cannot divide")
}

test("cpuPercentUsesTicksNotNanoseconds") {
    let percent = ProcUsage.cpuPercent(
        previous: CPUTicks(user: 0, system: 0),
        current: CPUTicks(user: 48_000_000, system: 24_000_000),
        elapsed: 6,
        numer: 125,
        denom: 3
    )
    check(percent == 50, "3 s busy in a 6 s window is 50 % of one core, got \(percent as Any)")
}

test("systemCPUPercent") {
    check(ProcUsage.percent(previous: CPULoad(busy: 0, total: 0), current: CPULoad(busy: 50, total: 200)) == 25, "50 of 200 ticks is 25 %")
    check(ProcUsage.percent(previous: CPULoad(busy: 10, total: 10), current: CPULoad(busy: 10, total: 10)) == nil, "no elapsed ticks")
    check(ProcUsage.percent(previous: CPULoad(busy: 10, total: 10), current: CPULoad(busy: 1, total: 2)) == nil, "counters went backwards")
}

test("cpuPercentRefusesAnUnusableBaseline") {
    let previous = CPUTicks(user: 10, system: 10)
    check(ProcUsage.cpuPercent(previous: previous, current: CPUTicks(user: 20, system: 20), elapsed: 0, numer: 125, denom: 3) == nil, "zero elapsed time")
    check(ProcUsage.cpuPercent(previous: previous, current: CPUTicks(user: 1, system: 1), elapsed: 1, numer: 125, denom: 3) == nil, "counters went backwards: the pid was reused")
}

test("footprintLabels") {
    check(ProcUsage.footprintLabel(1_800_000_000) == "1.8 GB", "GB")
    check(ProcUsage.footprintLabel(420_000_000) == "420 MB", "MB")
    check(ProcUsage.footprintLabel(9_000) == "9 KB", "KB")
}

test("pressureLevels") {
    check(MemoryPressure.from(sysctlLevel: 1) == .normal, "1 is normal")
    check(MemoryPressure.from(sysctlLevel: 2) == .warning, "2 is warning")
    check(MemoryPressure.from(sysctlLevel: 4) == .critical, "4 is critical")
    check(MemoryPressure.from(sysctlLevel: 3) == .unknown, "an unlisted level is unknown, not normal")
    check(MemoryPressure.from(sysctlLevel: nil) == .unavailable, "no sysctl value is unavailable")
    check(MemoryPressure.warning.label == "WARN", "warning label")
}

test("thermalLabelsSayWhoReports") {
    check(Thermal.label(rawValue: 0) == "Nominal", "nominal")
    check(Thermal.label(rawValue: 1) == "Fair", "fair")
    check(Thermal.label(rawValue: 2) == "Serious", "serious")
    check(Thermal.label(rawValue: 3) == "Critical", "critical")
    check(Thermal.summary(rawValue: 1) == "Thermal Fair (macOS reports)", "the wording names macOS")
    check(!Thermal.summary(rawValue: 2).lowercased().contains("throttl"), "never claim throttling")
}

test("prismArgsFromTheRealCapture") {
    let argv = javaSnapshot(pid: 42).argv
    check(PrismLaunchArgs.isPrismGame(argv), "EntryPoint is last")
    let args = PrismLaunchArgs.parse(argv)
    check(args?.instanceID == "Fabulously Optimized", "instance id keeps its space, got \(args?.instanceID ?? "nil")")
    check(args?.displayName == "Fabulously Optimized", "dock name after the first ': '")
    check(args?.instanceRoot == "/Users/rayhan/Library/Application Support/PrismLauncher/instances/Fabulously Optimized", "instance root")
}

test("prismArgsQuotedDockName") {
    let args = PrismLaunchArgs.parse(javaSnapshot(pid: 1, instance: "My Pack", dock: "\"Prism Launcher: My Pack\"").argv)
    check(args?.displayName == "My Pack", "literal quotes are stripped, got \(args?.displayName ?? "nil")")
}

test("prismArgsWithoutDockName") {
    let args = PrismLaunchArgs.parse(javaSnapshot(pid: 1, instance: "Plain", dock: nil).argv)
    check(args?.displayName == nil, "no dock name means no display name")
    check(args?.instanceID == "Plain", "the instance id still identifies it")
}

test("prismArgsAdditionalInstanceDir") {
    var argv = javaSnapshot(pid: 1).argv
    argv[argv.count - 2] = "-cp"
    argv[4] = "-Djava.library.path=/Volumes/Games/Prism/instances/Second Pack/natives"
    let args = PrismLaunchArgs.parse(argv)
    check(args?.instanceID == "Second Pack", "the last /instances/ wins, got \(args?.instanceID ?? "nil")")
}

test("prismArgsRejectOtherJvms") {
    var vanilla = javaSnapshot(pid: 1).argv
    vanilla[vanilla.count - 1] = "net.minecraft.client.main.Main"
    check(PrismLaunchArgs.parse(vanilla) == nil, "the vanilla launcher is not Prism")
    check(PrismLaunchArgs.parse(["java", "-version"]) == nil, "Prism's JavaCheck probe is not a game")
}

test("classifiesPrismMinecraft") {
    let games = GameClassifier.classify([javaSnapshot(pid: 42)])
    check(games.count == 1, "one game")
    check(games.first?.kind == .minecraft, "minecraft")
    check(games.first?.pid == 42, "pid")
    check(games.first?.displayName == "Fabulously Optimized", "the instance names the row")
    check(games.first?.logPaths.first?.hasSuffix("/instances/Fabulously Optimized/minecraft/logs/latest.log") == true, "measured log path, got \(games.first?.logPaths.first ?? "none")")
    check(games.first?.logPaths.count == 2, "both Prism game-folder spellings are tried")
}

test("classifiesRobloxPlayerCopies") {
    for path in [
        "/Applications/Roblox.app/Contents/MacOS/RobloxPlayer",
        "/Users/rayhan/Library/Roblox/UnzippedBundle/Roblox.app/Contents/MacOS/RobloxPlayer",
    ] {
        let games = GameClassifier.classify([ProcessSnapshot(pid: 7, path: path, argv: [path])])
        check(games.first?.kind == .roblox, "Roblox at \(path)")
    }
}

test("ignoresRobloxStudioInstallerAndHelpers") {
    for path in [
        "/Applications/RobloxStudio.app/Contents/MacOS/RobloxStudio",
        "/Applications/RobloxPlayerInstaller.app/Contents/MacOS/RobloxPlayer",
        "/Applications/Roblox.app/Contents/MacOS/RobloxPlayerMenuBar",
    ] {
        check(GameClassifier.classify([ProcessSnapshot(pid: 7, path: path, argv: [path])]).isEmpty, "not a game: \(path)")
    }
}

test("twoJvmsPickTheBusiestAndCountThem") {
    let games = GameClassifier.classify([
        javaSnapshot(pid: 10, cpu: 2),
        javaSnapshot(pid: 11, instance: "Other", cpu: 9, dock: "Prism Launcher: Other"),
    ])
    check(games.first?.pid == 11, "the highest cumulative CPU is the subject")
    check(games.first?.count == 2, "and the count says two exist")
    check(games.first?.displayName == "Other", "the busiest instance keeps its own name, got \(games.first?.displayName ?? "nil")")
}

test("detectsThePrismLauncherItself") {
    let launcher = ProcessSnapshot(pid: 5, path: "/Applications/Prism Launcher.app/Contents/MacOS/prismlauncher", argv: [])
    check(GameClassifier.isPrismLauncherRunning([launcher]), "launcher running")
    check(!GameClassifier.isPrismLauncherRunning([javaSnapshot(pid: 1)]), "a game JVM is not the launcher")
}

func scanned(_ log: String, chunks: Int = 1) -> Bool {
    var scan = WorldLoadCheck.Scan()
    let size = max(1, log.count / max(1, chunks))
    var index = log.startIndex
    while index < log.endIndex {
        let end = log.index(index, offsetBy: size, limitedBy: log.endIndex) ?? log.endIndex
        scan.feed(String(log[index..<end]))
        index = end
    }
    return scan.finish()
}

test("worldLoadMarkers") {
    check(WorldLoadCheck.isLoad("[12:00:00] [Render thread/INFO]: Preparing spawn area: 42%"), "spawn area")
    check(WorldLoadCheck.isLoad("[12:00:00] [Render thread/INFO]: Time elapsed: 1834 ms"), "world load timing")
    check(WorldLoadCheck.isLoad("[12:00:00] [Render thread/INFO]: Loaded 1024 advancements"), "advancements")
    check(WorldLoadCheck.isLoad("[12:00:00] [Render thread/INFO]: Steve joined the game"), "joined")
    check(!WorldLoadCheck.isLoad("[12:00:00] [main/INFO]: Loaded 31 mods"), "loading mods is not loading a world")
    check(!WorldLoadCheck.isLoad("[12:00:00] [main/INFO]: Starting Minecraft 1.21.1"), "startup is not a world")
    check(!WorldLoadCheck.isLoad("[12:00:00] [main/INFO]: Loaded 0 advancements"), "zero advancements is not a loaded world")
}

// The exact lines this Mac's own session wrote on 2026-11-24 (Fabric, joined a server).
test("worldLoadScanReadsARealSession") {
    let joined = "[15:19:27] [Render thread/INFO]: Loaded 460 advancements"
    let left = "[15:44:06] [Render thread/INFO]: Stopping worker threads"
    check(scanned("[15:18:13] [main/INFO]: Loading Minecraft 26.1.2 with Fabric Loader 0.19.3\n\(joined)\n"), "a real join line is evidence")
    check(!scanned("\(joined)\n\(left)\n"), "leaving the world means the title screen, not playing")
    check(scanned("\(joined)\n\(left)\n\(joined)\n"), "joining again counts again")
}

// Measured across this Mac's 68 Prism logs: 552 of 761 "Stopping worker threads" lines are
// followed by "Started N worker threads". A resource-pack reload logs that pair while the player
// is still in the world, so treating every stop as an unload loses real gameplay.
test("worldLoadIgnoresResourcePackReload") {
    let load = "[15:19:27] [Render thread/INFO]: Loaded 460 advancements"
    let stop = "[09:48:07] [Render thread/INFO]: Stopping worker threads"
    let start = "[09:48:07] [Render thread/INFO]: Started 2 worker threads"
    check(scanned("\(load)\n\(stop)\n\(start)\n[09:48:12] [Render thread/INFO]: [CHAT] still here\n"), "a reload is not leaving the world")
    check(scanned("\(load)\n\(stop)\n\(start)\n\(stop)\n\(start)\n"), "two reloads in a row")
    check(scanned("\(load)\n\(stop)\n\(start)\n\(stop)\n\(start)\n\(load)\n\(stop)\n[15:44:06] [Render thread/INFO]: [ETF]: emissive suffixes loaded: [_e]\n") == false, "a reload before a real unload does not keep the world")
}

// Two voicechat shutdown lines can sit between the stop and the restart (2026-10-23 log), so the
// lookahead cannot be a single adjacent line.
test("worldLoadIgnoresAnInterleavedReload") {
    let log = """
    [21:28:29] [Render thread/INFO]: Loaded 460 advancements
    [21:28:29] [Render thread/INFO]: Stopping worker threads
    [21:28:29] [AudioChannelThread-a355e78f-3a60-342c-add4-e9de8aedc599/INFO]: [voicechat] Closed audio channel a355e78f-3a60-342c-add4-e9de8aedc599
    [21:28:29] [VoiceChatConnectionThread/INFO]: [voicechat] Closing audio channel 3b09e8c3-2adc-4164-a9cc-e40e510d8f66
    [21:28:29] [Render thread/INFO]: Started 2 worker threads
    """
    check(scanned(log), "an interleaved reload is still a reload")
    check(scanned(log, chunks: 5), "and chunking does not change it")
}

// The exact lines this Mac wrote on 2026-11-24 at 15:19:52, when walking through a Nether portal:
// two stop/start pairs with no advancement line between them.
test("worldLoadIgnoresDimensionChange") {
    let log = """
    [15:19:27] [Render thread/INFO]: Loaded 460 advancements
    [15:19:52] [Render thread/INFO]: Reloading pipeline on dimension change: minecraft:the_nether => minecraft:overworld
    [15:19:52] [Render thread/INFO]: Stopping worker threads
    [15:19:52] [Render thread/INFO]: Started 2 worker threads
    [15:19:52] [Render thread/INFO]: Stopping worker threads
    [15:19:52] [Render thread/INFO]: Started 2 worker threads
    [15:19:52] [Render thread/WARN]: Server side doesn't have XaeroLib installed! Resetting.
    """
    check(scanned(log), "a portal is not leaving the world")
    check(scanned(log, chunks: 9), "and the chunk split does not change it")
}

// A real leave: the stop is followed by mod shutdown lines, never by "Started ... worker threads".
test("worldLoadClearsWhenTheClientReallyLeaves") {
    let load = "[15:19:27] [Render thread/INFO]: Loaded 460 advancements"
    let stop = "[15:44:06] [Render thread/INFO]: Stopping worker threads"
    check(!scanned("\(load)\n\(stop)\n[15:44:06] [Render thread/INFO]: [ETF]: emissive suffixes loaded: [_e]\n"), "left to the title screen")
    check(!scanned("\(load)\n\(stop)\n[15:44:06] [Render thread/INFO]: Stopping!\n"), "quit the game from a world")
}

test("worldLoadScanIgnoresChunkBoundaries") {
    let log = "[15:19:27] [Render thread/INFO]: Loaded 460 advancements\n[15:20:00] [Render thread/INFO]: [CHAT] hi\n"
    check(scanned(log, chunks: 7), "a marker split across chunks still counts")
    check(scanned(log, chunks: 1), "and one whole chunk agrees")
}

// Measured: this session's log grew 132 KB in half an hour of chat, so no fixed tail is enough.
test("worldLoadScanSurvivesALongSession") {
    var log = "[15:19:27] [Render thread/INFO]: Loaded 460 advancements\n"
    for line in 0..<3000 { log += "[15:30:\(line % 60)] [Render thread/INFO]: [CHAT] \(line) a chat line with some length to it\n" }
    check(log.utf8.count > 128 * 1024, "the fixture is longer than the old 64 KB tail")
    check(scanned(log, chunks: 40), "the join line is still found at the start")
}

test("worldLoadNeedsAFreshLog") {
    let started = Date(timeIntervalSince1970: 1000)
    check(WorldLoadCheck.evaluate(logModified: Date(timeIntervalSince1970: 1100), jvmStarted: started, worldLoaded: true), "written since this JVM started")
    check(!WorldLoadCheck.evaluate(logModified: Date(timeIntervalSince1970: 900), jvmStarted: started, worldLoaded: true), "a stale log from an earlier session is not evidence")
    check(!WorldLoadCheck.evaluate(logModified: nil, jvmStarted: started, worldLoaded: true), "no log, no evidence")
    check(!WorldLoadCheck.evaluate(logModified: Date(timeIntervalSince1970: 1100), jvmStarted: started, worldLoaded: false), "a fresh log with no world is not a world")
}

test("onlyWorldLoadedSaysPlaying") {
    check(GameEvidence.worldLoaded.minecraftText == "Minecraft playing", "level 3")
    check(GameEvidence.gameJvmStarted.minecraftText == "Minecraft started", "level 2")
    check(!GameEvidence.gameJvmStarted.minecraftText.lowercased().contains("playing"), "level 2 must not claim playing")
    check(!GameEvidence.launcherRunning.saysPlaying, "level 1 must not claim playing")
    check(GameEvidence.launcherRunning.minecraftText.contains("Prism Launcher"), "level 1 names the launcher")
    check(GameEvidence.worldLoaded > GameEvidence.gameJvmStarted, "levels are ordered")
}

test("backgroundAppsSelect") {
    let apps = [
        AppUsage(pid: 1, name: "Chrome", cpuPercent: 42, footprintBytes: 1_800_000_000, isRegular: true),
        AppUsage(pid: 2, name: "Finder", cpuPercent: 0, footprintBytes: 100_000_000, isRegular: true),
        AppUsage(pid: 3, name: "GameMode", cpuPercent: 0, footprintBytes: 12_000_000, isRegular: true),
        AppUsage(pid: 4, name: "Minecraft", cpuPercent: 99, footprintBytes: 2_000_000_000, isRegular: true),
        AppUsage(pid: 5, name: "WindowServer", cpuPercent: 30, footprintBytes: 900_000_000, isRegular: false),
        AppUsage(pid: 6, name: "Spotify", cpuPercent: nil, footprintBytes: 900_000_000, isRegular: true),
        AppUsage(pid: 7, name: "Slack", cpuPercent: 12, footprintBytes: 400_000_000, isRegular: true),
    ]
    let selected = BackgroundApps.select(apps, excluding: [3, 4], hidden: ["slack"])
    check(selected.map(\.pid) == [1, 2, 6], "regular only, game and self excluded, hidden filtered, CPU then footprint: got \(selected.map(\.pid))")
}

test("backgroundAppsTopFive") {
    let apps = (1...8).map { index in
        AppUsage(pid: Int32(index), name: "App\(index)", cpuPercent: Double(index), footprintBytes: 1_000_000, isRegular: true)
    }
    let selected = BackgroundApps.select(apps, excluding: [], hidden: [])
    check(selected.count == 5, "top five")
    check(selected.first?.pid == 8, "the busiest first")
}

func appSample(pid: Int32, name: String, ticks: UInt64, footprint: UInt64 = 1_000_000, regular: Bool = true) -> ProcessSample {
    ProcessSample(
        pid: pid,
        path: "/Applications/\(name).app/Contents/MacOS/\(name)",
        ticks: CPUTicks(user: ticks, system: 0),
        footprint: footprint,
        isRegularApp: regular,
        appName: name
    )
}

func minecraftGame(pid: Int32 = 42, count: Int = 1, translated: Bool = false) -> DetectedGame {
    let root = "/Users/rayhan/Library/Application Support/PrismLauncher/instances/Fabulously Optimized"
    return DetectedGame(
        kind: .minecraft,
        pid: pid,
        displayName: "Fabulously Optimized",
        logPaths: ["\(root)/minecraft/logs/latest.log", "\(root)/.minecraft/logs/latest.log"],
        translated: translated,
        count: count
    )
}

func makeReport(
    first: [ProcessSample] = [],
    second: [ProcessSample] = [],
    elapsed: TimeInterval = 5,
    games: [DetectedGame] = [],
    launcher: Bool = false,
    world: Bool = false,
    ownPID: Int32 = 1,
    lowPower: Bool = false
) -> MenuReport {
    MenuReport.make(
        firstPose: first,
        secondPose: second,
        elapsed: elapsed,
        systemPercent: 20,
        pressure: .warning,
        thermal: Thermal.summary(rawValue: 1),
        ownPID: ownPID,
        games: games,
        launcherRunning: launcher,
        worldLoaded: world,
        timebaseNumer: 125,
        timebaseDenom: 3,
        lowPowerMode: lowPower
    )
}

test("reportPicksTheEvidenceLevel") {
    check(makeReport(games: [minecraftGame()], launcher: true, world: true).minecraft == .worldLoaded, "log evidence means playing")
    check(makeReport(games: [minecraftGame()], launcher: true, world: false).minecraft == .gameJvmStarted, "no log evidence means started")
    check(makeReport(launcher: true).minecraft == .launcherRunning, "launcher only")
    check(makeReport().minecraft == nil, "nothing running")
    check(makeReport(games: [minecraftGame()], world: true).minecraftName == "Fabulously Optimized", "the instance is named")
    check(makeReport(games: [minecraftGame(count: 2)], world: true).minecraftName == "Fabulously Optimized (2 running)", "two instances are not summed")
}

test("reportExcludesTheGameAndItselfFromTheApps") {
    let first = [appSample(pid: 3, name: "GameMode", ticks: 0), appSample(pid: 4, name: "Minecraft", ticks: 0), appSample(pid: 5, name: "Chrome", ticks: 0)]
    let second = [appSample(pid: 3, name: "GameMode", ticks: 24_000_000), appSample(pid: 4, name: "Minecraft", ticks: 24_000_000), appSample(pid: 5, name: "Chrome", ticks: 12_000_000)]
    let report = makeReport(first: first, second: second, games: [minecraftGame(pid: 4)], ownPID: 3)
    check(report.apps.map(\.pid) == [5], "only Chrome remains, got \(report.apps.map(\.pid))")
    check(report.apps.first?.cpuPercent == 10, "0.5 s busy over 5 s is 10 %, got \(report.apps.first?.cpuPercent as Any)")
}

test("reportCarriesTheSystemFacts") {
    let report = makeReport()
    check(report.cpuPercent == 20, "system CPU")
    check(report.pressure == .warning, "pressure")
    check(report.thermal == "Thermal Fair (macOS reports)", "thermal wording")
    check(!report.robloxRunning, "roblox not running")
}

// Low Power Mode is one of the facts macOS reports; it is named only when it is on, because
// "off" is not news and the row is already three facts long.
test("systemRowNamesLowPowerModeOnlyWhenOn") {
    check(makeReport(lowPower: true).systemTitle.contains("Low Power Mode"), "on: \(makeReport(lowPower: true).systemTitle)")
    check(!makeReport(lowPower: false).systemTitle.contains("Low Power Mode"), "off says nothing")
    check(makeReport(lowPower: false).systemTitle.hasPrefix("CPU 20%"), "the CPU figure stays first: \(makeReport(lowPower: false).systemTitle)")
}

// Before the first scan finishes there is no evidence, and "not running" would be a guess.
test("gameRowsSayCheckingBeforeTheFirstScan") {
    check(GameRowText.checking(.minecraft) == "Minecraft — checking…", "minecraft")
    check(GameRowText.checking(.roblox) == "Roblox — checking…", "roblox")
    check(!GameRowText.checking(.minecraft).lowercased().contains("playing"), "checking is not playing")
}

test("reportMarksRobloxRunning") {
    let roblox = DetectedGame(kind: .roblox, pid: 8, displayName: "Roblox", logPaths: [], translated: false, count: 1)
    check(makeReport(games: [roblox]).robloxRunning, "roblox row")
}

// MARK: - M4: Gaming Mode and quitting

test("gamingModeScansThenArms") {
    check(GamingMode.transition(.off, on: .enable) == .scanning, "off -> scanning")
    check(GamingMode.transition(.scanning, on: .scanFinished) == .armed, "scanning -> armed")
    check(GamingMode.transition(.armed, on: .disable) == .off, "armed -> off")
}

test("gamingModeDoubleEnableIsANoOp") {
    check(GamingMode.transition(.scanning, on: .enable) == .scanning, "enabling again cannot restart the scan")
    check(GamingMode.transition(.armed, on: .enable) == .armed, "enabling again while armed changes nothing")
}

test("gamingModeDisableDiscardsAnInFlightScan") {
    check(GamingMode.transition(.scanning, on: .disable) == .off, "disable stops the scan")
    check(GamingMode.transition(.off, on: .scanFinished) == .off, "a late result cannot arm a disabled app")
    check(GamingMode.transition(.off, on: .disable) == .off, "disabling an off app is one state")
}

test("quitPolicyConfirmsAGracefulQuitOnly") {
    let decision = QuitPolicy.decide(pid: 5, name: "Chrome", isRegularApp: true, hasRunningApplication: true, gamePIDs: [42], ownPID: 3)
    check(decision == .confirm(.app(name: "Chrome", pid: 5)), "a regular app is confirmed, then terminate()")
    let bare = QuitPolicy.decide(pid: 6, name: "Firefox", isRegularApp: true, hasRunningApplication: false, gamePIDs: [42], ownPID: 3)
    check(bare == .confirm(.process(pid: 6)), "a pid without an NSRunningApplication still needs confirmation, then SIGTERM")
}

test("quitPolicyRejectsAGameSelfAndNonApps") {
    check(
        QuitPolicy.decide(pid: 42, name: "Minecraft", isRegularApp: true, hasRunningApplication: true, gamePIDs: [42], ownPID: 3) == .refuse(.game(pid: 42)),
        "a detected game is never a quit target"
    )
    check(
        QuitPolicy.decide(pid: 42, name: "Minecraft", isRegularApp: false, hasRunningApplication: true, gamePIDs: [42], ownPID: 3) == .refuse(.game(pid: 42)),
        "the game refusal wins over every other rule"
    )
    check(
        QuitPolicy.decide(pid: 3, name: "GameMode", isRegularApp: true, hasRunningApplication: true, gamePIDs: [], ownPID: 3) == .refuse(.ownProcess),
        "never ourselves"
    )
    check(
        QuitPolicy.decide(pid: 7, name: "WindowServer", isRegularApp: false, hasRunningApplication: false, gamePIDs: [], ownPID: 3) == .refuse(.notARegularApp),
        "only regular background apps"
    )
}

test("quitWatchGivesUpAfterFiveSeconds") {
    check(!QuitWatch.isOverdue(started: 10, now: 14.9), "still waiting")
    check(QuitWatch.isOverdue(started: 10, now: 15), "five seconds is the deadline")
    check(!QuitWatch.isOverdue(started: 10, now: 9), "a clock that went backwards is not overdue")
}

test("hiddenAppsKeepSessionAndPersistedScopesApart") {
    let store = freshStore()
    var hidden = HiddenApps(store: store)
    hidden.hideThisSession("Chrome")
    check(hidden.isHidden("chrome"), "session hide is case-insensitive")
    check(!HiddenApps(store: store).isHidden("Chrome"), "session hide does not survive relaunch")
    hidden.hideForever("Slack")
    check(HiddenApps(store: store).isHidden("SLACK"), "never-suggest survives relaunch")
    check(hidden.isHidden("slack"), "and is visible in the same session")
    check(!hidden.isHidden("Firefox"), "unrelated apps stay visible")
}

// Never suggest is permanent state with no in-app exit until this existed; forgetting must clear
// both scopes and the persisted key, or the row stays gone after a relaunch.
test("hiddenAppsCanBeForgotten") {
    let store = freshStore()
    var hidden = HiddenApps(store: store)
    hidden.hideForever("Discord")
    hidden.hideThisSession("Firefox")
    check(hidden.isHidden("Discord") && hidden.isHidden("Firefox"), "both scopes start hidden")
    check(!hidden.hidden.isEmpty, "the menu row is shown while anything is hidden")
    hidden.forgetAll()
    check(!hidden.isHidden("Discord"), "never-suggest is undone in this session")
    check(!hidden.isHidden("Firefox"), "the session hide is undone too")
    check(HiddenApps(store: store).neverSuggest.isEmpty, "and the persisted key is gone")
    check(!HiddenApps(store: store).isHidden("Discord"), "so it stays gone after relaunch")
}

// The rows the menu actually shows. The instance name is appended only when there is a game JVM
// (a launcher-only row has no instance), and Rosetta is a fact about that JVM, not a guess.
test("minecraftRowNamesTheInstanceAndTheLevel") {
    let idle = makeReport()
    check(idle.minecraftTitle == "Minecraft — not running", "nothing running: \(idle.minecraftTitle)")
    check(idle.robloxTitle == "Roblox — not running", "roblox idle")
    check(makeReport(launcher: true).minecraftTitle == "Prism Launcher running — no game JVM", "launcher only")
    check(makeReport(games: [minecraftGame()]).minecraftTitle == "Minecraft started · Fabulously Optimized", "level 2 names the instance")
    check(makeReport(games: [minecraftGame()], world: true).minecraftTitle == "Minecraft playing · Fabulously Optimized", "level 3 names the instance")
    check(makeReport(games: [minecraftGame(count: 2)], world: true).minecraftTitle == "Minecraft playing · Fabulously Optimized (2 running)", "two instances say so")
    let roblox = DetectedGame(kind: .roblox, pid: 8, displayName: "Roblox", logPaths: [], translated: false, count: 1)
    check(makeReport(games: [roblox]).robloxTitle == "Roblox running", "roblox row")
}

test("minecraftRowWarnsAboutRosettaOnlyWhenTranslated") {
    let translated = makeReport(games: [minecraftGame(translated: true)], world: true)
    check(translated.minecraftTitle.contains("Rosetta JVM — x86_64"), "translated: \(translated.minecraftTitle)")
    check(!makeReport(games: [minecraftGame()], world: true).minecraftTitle.contains("Rosetta"), "a native JVM gets no warning")
}

// The exit watch ends with a fact (the app is still there) and a next step the user can take.
// It never claims a force, because no force exists.
test("quitWatchNamesTheAppItGaveUpOn") {
    let text = QuitWatch.stillRunningText(name: "Chrome")
    check(text.contains("Chrome"), "names the app: \(text)")
    check(text.contains("didn't quit"), "says what happened: \(text)")
    check(text.contains("its own menu"), "points at the app's own quit: \(text)")
    check(!text.lowercased().contains("force"), "never claims a force: \(text)")
}

// Proves the harness can fail, so a green run means something.
if CommandLine.arguments.contains("--self-check") {
    check(false, "self-check must fail")
}

if failures == 0 {
    print("all tests passed")
} else {
    FileHandle.standardError.write(Data("\(failures) failed check(s)\n".utf8))
}
exit(failures == 0 ? 0 : 1)
