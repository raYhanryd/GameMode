import AppKit
import Darwin
import GameModeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings: Settings
    private let probe = LatencyProbe()
    private let probeQueue = DispatchQueue(label: "gamemode.probe", qos: .utility)
    // Sampling gets its own queue: it sleeps for a second between poses, and on the probe queue
    // that delay pushed probes past their 1 s timeout (measured: a false "no reply within 1 s").
    private let samplingQueue = DispatchQueue(label: "gamemode.sampling", qos: .utility)

    private var statusItem: NSStatusItem?
    private var gamingModeMenuItem: NSMenuItem?
    private var networkMenuItem: NSMenuItem?
    private var targetMenuItem: NSMenuItem?
    private var intervalMenuItem: NSMenuItem?
    private var latencyMenuItem: NSMenuItem?
    private var minecraftMenuItem: NSMenuItem?
    private var robloxMenuItem: NSMenuItem?
    private var systemMenuItem: NSMenuItem?
    private var appsHeaderItem: NSMenuItem?
    private var appItems: [NSMenuItem] = []
    private var appsEmptyItem: NSMenuItem?
    private var resetHiddenItem: NSMenuItem?
    private var refreshMenuItem: NSMenuItem?

    // M4 state. The state machine is the guard for enable/disable races; `scanToken` discards a
    // scan that was in flight when the user disabled and enabled again.
    private var modeState: GamingModeState = .off
    private var scanToken = 0
    private var samplingToken = 0
    private var hiddenApps = HiddenApps()
    private var currentApps: [AppUsage] = []
    private var detectedGames: [DetectedGame] = []

    private var timer: DispatchSourceTimer?
    private var window = LatencyWindow()
    private var gate = TitleGate()
    private var plan = MonitoringPlan(probeLatency: false, menuDetail: false)
    private var mode: ProbeMode = .icmp
    private var menuOpen = false
    private var probing = false
    private var idleImage: NSImage?
    private var armedImage: NSImage?
    private var warningImage: NSImage?
    private var iconState: StatusIconState?

    init(settings: Settings = Settings()) {
        self.settings = settings
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostic only, behind --tcp: force the TCP-connect path, which ICMP normally hides.
        if ProcessInfo.processInfo.arguments.contains("--tcp") {
            probe.useTCPForDiagnostics()
        }

        // Diagnostic only, behind --probe-once: the shipped probe path, one probe, then exit.
        if ProcessInfo.processInfo.arguments.contains("--probe-once") {
            runSingleProbeDiagnostic()
        }

        // Icon only while monitoring is off; a title appears only when there is a number to show.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            // Monospaced digits keep the item from re-laying out as the number changes.
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        let menu = buildMenu()
        menu.delegate = self
        statusItem?.menu = menu

        applyPlan(resetStats: true)

        // Gaming Mode always starts off: the toggle is cleared here rather than restored, so a
        // launch never begins with a scan or a probe timer the user did not ask for this session.
        settings.clearGamingModeAtLaunch()

        // Diagnostic only, behind --dump-menu: one synchronous probe, then the menu-open path, so
        // the dumped rows show a real result or a real failure reason.
        if ProcessInfo.processInfo.arguments.contains("--dump-menu") {
            guard let menu = statusItem?.menu else { exit(1) }
            if plan.probeLatency {
                let result = probe.probe(host: settings.target)
                mode = result.1
                window.record(result.0)
            }
            menuWillOpen(menu)
            // The two-pose report lands asynchronously, so an immediate dump would always read
            // "checking…". A caller measuring can ask the process to let the report land first.
            let settleMs = Int(ProcessInfo.processInfo.environment["GAMEMODE_DUMP_SETTLE_MS"] ?? "") ?? 0
            if settleMs > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(Double(settleMs) / 1000))
            }
            for item in menu.items {
                if item.isSeparatorItem {
                    print("item <separator>")
                    continue
                }
                let state = item.state == .on ? "on" : "off"
                print("item title=\"\(item.title)\" enabled=\(item.isEnabled) hidden=\(item.isHidden) state=\(state)")
                if let submenu = item.submenu {
                    let entries = submenu.items.map { "\($0.title)\($0.state == .on ? "*" : "")" }
                    print("  submenu: \(entries.joined(separator: " "))")
                }
            }
            print("status title=\"\(statusItem?.button?.title ?? "")\"")
            exit(0)
        }

        if ProcessInfo.processInfo.arguments.contains("--print-launch-ms") {
            let ms = Self.millisecondsSinceExec()
            let ok = statusItem?.button != nil
            let hasImage = statusItem?.button?.image != nil
            let menuOn = gamingModeMenuItem?.state == .on
            print("READY ms=\(String(format: "%.1f", ms)) status_item=\(ok) image=\(hasImage) menu_on=\(menuOn)")
            fflush(stdout)
        }
    }

    // MARK: - Menu

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        // Items are enabled by us, not by the responder chain: a disabled row must stay disabled
        // and Refresh must be enabled only while there is something to probe.
        menu.autoenablesItems = false

        let gaming = NSMenuItem(title: "Gaming Mode", action: #selector(toggleGamingMode), keyEquivalent: "g")
        gaming.target = self
        gaming.toolTip = "Enables monitoring while you play."
        menu.addItem(gaming)
        gamingModeMenuItem = gaming

        let network = NSMenuItem(title: "Latency monitoring", action: #selector(toggleNetwork), keyEquivalent: "")
        network.target = self
        network.toolTip = "Round-trip to the target below. Off by default: it says nothing about a server's location."
        menu.addItem(network)
        networkMenuItem = network

        let target = NSMenuItem(title: "", action: #selector(editTarget), keyEquivalent: "")
        target.target = self
        menu.addItem(target)
        targetMenuItem = target

        let interval = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let cadences = NSMenu()
        cadences.autoenablesItems = false
        for seconds in Settings.allowedIntervals {
            let item = NSMenuItem(title: "\(seconds) s", action: #selector(setInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            cadences.addItem(item)
        }
        interval.submenu = cadences
        menu.addItem(interval)
        intervalMenuItem = interval

        menu.addItem(.separator())

        let latency = NSMenuItem(title: "Latency", action: nil, keyEquivalent: "")
        latency.isEnabled = false
        menu.addItem(latency)
        latencyMenuItem = latency

        // Sections exist only while Gaming Mode is on; when it is off they stay hidden, leaving the
        // four always-present controls (Gaming Mode, latency, target, cadence), Refresh and Quit.
        menu.addItem(.separator())

        let minecraft = NSMenuItem(title: "Minecraft — not running", action: nil, keyEquivalent: "")
        minecraft.isEnabled = false
        minecraft.isHidden = true
        menu.addItem(minecraft)
        minecraftMenuItem = minecraft

        let roblox = NSMenuItem(title: "Roblox — not running", action: nil, keyEquivalent: "")
        roblox.isEnabled = false
        roblox.isHidden = true
        menu.addItem(roblox)
        robloxMenuItem = roblox

        let system = NSMenuItem(title: "CPU —", action: nil, keyEquivalent: "")
        system.isEnabled = false
        system.isHidden = true
        menu.addItem(system)
        systemMenuItem = system

        menu.addItem(.separator())

        let appsHeader = NSMenuItem(title: "Heavy background apps", action: nil, keyEquivalent: "")
        appsHeader.isEnabled = false
        appsHeader.isHidden = true
        menu.addItem(appsHeader)
        appsHeaderItem = appsHeader

        // One row per background app; the row's submenu is the only place a quit can be asked for,
        // and the game is never in this list (`MenuReport.make` excludes its pid).
        for _ in 0..<5 {
            let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            row.isEnabled = false
            row.isHidden = true
            let actions = NSMenu()
            actions.autoenablesItems = false
            for (title, action) in [
                ("Quit…", #selector(quitBackgroundApp(_:))),
                ("Hide this session", #selector(hideAppThisSession(_:))),
                ("Never suggest", #selector(neverSuggestApp(_:))),
            ] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.isEnabled = false
                actions.addItem(item)
            }
            row.submenu = actions
            menu.addItem(row)
            appItems.append(row)
        }

        let appsEmpty = NSMenuItem(title: "no other apps running", action: nil, keyEquivalent: "")
        appsEmpty.isEnabled = false
        appsEmpty.isHidden = true
        menu.addItem(appsEmpty)
        appsEmptyItem = appsEmpty

        // The one way back from "Never suggest"; hidden until something is actually hidden.
        let resetHidden = NSMenuItem(title: "Reset hidden apps", action: #selector(resetHiddenApps), keyEquivalent: "")
        resetHidden.target = self
        resetHidden.toolTip = "Brings back apps you hid in this session or never suggested."
        resetHidden.isHidden = true
        menu.addItem(resetHidden)
        resetHiddenItem = resetHidden

        menu.addItem(.separator())

        let refresh = NSMenuItem(title: "Re-probe latency", action: #selector(refreshNow), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        refreshMenuItem = refresh

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit GameMode", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        return menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        plan = makePlan()
        updateMenuState()
        startMenuSampling()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        // The second pose is already in flight; its result is dropped rather than cancelled, which
        // is also why sampling is invalidated by a token and not by a cancellable work item.
        samplingToken += 1
        plan = makePlan()
    }

    private func makePlan() -> MonitoringPlan {
        MonitoringPlan.make(gamingMode: settings.gamingMode, networkEnabled: settings.networkEnabled, menuOpen: menuOpen)
    }

    private func updateMenuState() {
        gamingModeMenuItem?.state = settings.gamingMode ? .on : .off
        networkMenuItem?.state = settings.networkEnabled ? .on : .off
        targetMenuItem?.title = "Target: \(settings.target)…"
        intervalMenuItem?.title = "Every: \(settings.interval) s"
        for item in intervalMenuItem?.submenu?.items ?? [] {
            item.state = item.tag == settings.interval ? .on : .off
        }
        let armed = settings.gamingMode && settings.networkEnabled
        latencyMenuItem?.isHidden = !armed
        latencyMenuItem?.title = LatencyText.summary(window, mode: mode, target: settings.target)
        refreshMenuItem?.isEnabled = armed

        let gaming = settings.gamingMode
        minecraftMenuItem?.isHidden = !gaming
        robloxMenuItem?.isHidden = !gaming
        resetHiddenItem?.isHidden = !gaming || hiddenApps.hidden.isEmpty
        // Nothing measured by a previous open is repeated: the previous report can be hours old, so
        // the measured rows say they are checking and appear with this open's own report.
        systemMenuItem?.isHidden = true
        if gaming {
            minecraftMenuItem?.title = GameRowText.checking(.minecraft)
            robloxMenuItem?.title = GameRowText.checking(.roblox)
        }
        // The header and the "nothing to report" row wait for the report: opening the menu must
        // never claim there are no busy apps while the two poses are still being taken.
        appsHeaderItem?.isHidden = true
        appsEmptyItem?.isHidden = true
        appItems.forEach { $0.isHidden = true }
    }

    // MARK: - Actions

    @objc private func toggleGamingMode() {
        settings.gamingMode.toggle()
        handleMode(settings.gamingMode ? .enable : .disable)
        applyPlan(resetStats: true)
    }

    @objc private func toggleNetwork() {
        settings.networkEnabled.toggle()
        applyPlan(resetStats: true)
    }

    @objc private func setInterval(_ sender: NSMenuItem) {
        settings.interval = sender.tag
        applyPlan(resetStats: false)
    }

    /// Pressing any menu row closes the menu, so this cannot refresh rows the user is looking at;
    /// it does the one thing that outlives the menu — a probe, which updates the status item.
    @objc private func refreshNow() {
        tick()
    }

    @objc private func resetHiddenApps() {
        hiddenApps.forgetAll()
        updateMenuState()
    }

    @objc private func editTarget() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Probe target"
        alert.informativeText = "IPv4 address or hostname. This is the round trip to this host, not your game server."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = settings.target
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        settings.target = field.stringValue
        applyPlan(resetStats: true)
    }

    // MARK: - Monitoring

    private func applyPlan(resetStats: Bool) {
        plan = makePlan()
        if resetStats { window = LatencyWindow() }
        if plan.probeLatency {
            restartTimer()
        } else {
            stopTimer()
        }
        renderIcon()
        updateMenuState()
        paint(force: true)
    }

    private func restartTimer() {
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: .seconds(settings.interval), leeway: .milliseconds(300))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        let probe = self.probe
        probeQueue.async { probe.reset() }
    }

    private func tick() {
        guard plan.probeLatency, !probing else { return }
        probing = true
        let probe = self.probe
        let host = settings.target
        probeQueue.async { [weak self] in
            let result = probe.probe(host: host)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishProbe(result.0, mode: result.1) }
            }
        }
    }

    /// Only while the menu is open: two poses a second apart, so a per-app CPU % exists. The whole
    /// report is built on the probe queue; the main thread only applies it.
    private func startMenuSampling() {
        guard settings.gamingMode else { return }
        samplingToken += 1
        let token = samplingToken
        let hidden = hiddenApps.hidden
        // A `@Sendable` closure, not a DispatchWorkItem: a work item created inside a @MainActor
        // method inherits its isolation and then runs on this background queue, which is a real
        // actor violation (the Swift runtime reported it: "@MainActor function was not called on
        // the main thread"). Nothing here touches main-actor state.
        samplingQueue.async { [weak self] in
            let (report, games) = Self.buildMenuReport(hidden: hidden)
            guard let self else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.applyMenuReport(report, games: games, token: token) }
            }
        }
    }

    nonisolated private static func buildMenuReport(hidden: Set<String>) -> (MenuReport, [DetectedGame]) {
        let firstPose = SystemProbe.sampleProcesses()
        let firstLoad = SystemProbe.systemLoad()
        let firstAt = ProcessInfo.processInfo.systemUptime
        Thread.sleep(forTimeInterval: 1)
        let secondPose = SystemProbe.sampleProcesses()
        let secondLoad = SystemProbe.systemLoad()
        let elapsed = ProcessInfo.processInfo.systemUptime - firstAt
        return report(
            firstPose: firstPose,
            secondPose: secondPose,
            elapsed: elapsed,
            systemPercent: firstLoad.flatMap { first in secondLoad.flatMap { ProcUsage.percent(previous: first, current: $0) } },
            hidden: hidden
        )
    }

    /// One assembly for both poses and the one-shot scan: the two differ only in what they sampled,
    /// and keeping one call site is what stops the scan and the menu drifting apart.
    nonisolated private static func report(
        firstPose: [ProcessSample],
        secondPose: [ProcessSample],
        elapsed: TimeInterval,
        systemPercent: Double?,
        hidden: Set<String>
    ) -> (MenuReport, [DetectedGame]) {
        let snapshots = secondPose.map(\.snapshot)
        let games = GameClassifier.classify(snapshots)
        let minecraft = games.first { $0.kind == .minecraft }
        let report = MenuReport.make(
            firstPose: firstPose,
            secondPose: secondPose,
            elapsed: elapsed,
            systemPercent: systemPercent,
            pressure: SystemProbe.memoryPressure(),
            thermal: SystemProbe.thermalSummary(),
            ownPID: getpid(),
            games: games,
            launcherRunning: GameClassifier.isPrismLauncherRunning(snapshots),
            worldLoaded: minecraft.map { SystemProbe.worldLoaded($0) } ?? false,
            timebaseNumer: SystemProbe.timebase.numer,
            timebaseDenom: SystemProbe.timebase.denom,
            hiddenApps: hidden,
            lowPowerMode: SystemProbe.lowPowerMode
        )
        return (report, games)
    }

    private func applyMenuReport(_ report: MenuReport, games: [DetectedGame], token: Int) {
        guard menuOpen, token == samplingToken else { return }
        detectedGames = games
        renderGameRows(report)

        systemMenuItem?.title = report.systemTitle
        systemMenuItem?.isHidden = false

        appsHeaderItem?.isHidden = false
        renderApps(report.apps)
    }

    private func renderGameRows(_ report: MenuReport?) {
        minecraftMenuItem?.title = report?.minecraftTitle ?? "Minecraft — not running"
        robloxMenuItem?.title = report?.robloxTitle ?? "Roblox — not running"
    }

    /// The rows keep their identity; only their contents and whether they carry the three actions
    /// change. `currentApps` is the index the submenu items' tags point into.
    private func renderApps(_ apps: [AppUsage]) {
        currentApps = apps
        for (index, item) in appItems.enumerated() {
            guard index < apps.count else {
                item.isHidden = true
                item.isEnabled = false
                continue
            }
            let app = apps[index]
            let cpu = app.cpuPercent.map { String(format: "%.0f%% of a core", $0) } ?? "measuring"
            item.title = "\(app.name) · \(cpu) · \(ProcUsage.footprintLabel(app.footprintBytes))"
            item.toolTip = "pid \(app.pid)"
            item.isHidden = false
            item.isEnabled = true
            for action in item.submenu?.items ?? [] {
                action.tag = index
                action.isEnabled = true
            }
        }
        appsEmptyItem?.isHidden = !apps.isEmpty
    }

    // MARK: - M4: enable, quit, hide

    /// Enabling scans once and arms; anything else is the state machine's business, so a disable at
    /// any moment is one transition and a late scan result cannot arm a disabled app.
    private func handleMode(_ event: GamingModeEvent) {
        modeState = GamingMode.transition(modeState, on: event)
        switch modeState {
        case .scanning:
            startScan()
        case .armed:
            break
        case .off:
            // A scan already running is now stale, even if Gaming Mode comes straight back on.
            scanToken += 1
            detectedGames = []
        }
    }

    /// The scan's job is detection and arming: it records which pids are games (so a quit can never
    /// target one) and lets the state machine arm. What the rows show belongs to the menu's own
    /// two-pose report, so the scan builds no throwaway report and reads no game log.
    private func startScan() {
        scanToken += 1
        let token = scanToken
        samplingQueue.async { [weak self] in
            let games = GameClassifier.classify(SystemProbe.sampleProcesses().map(\.snapshot))
            guard let self else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finishScan(games: games, token: token) }
            }
        }
    }

    private func finishScan(games: [DetectedGame], token: Int) {
        guard token == scanToken, modeState == .scanning else { return }
        modeState = GamingMode.transition(modeState, on: .scanFinished)
        detectedGames = games
    }

    @objc private func quitBackgroundApp(_ sender: NSMenuItem) {
        guard let app = currentApps[safe: sender.tag] else { return }
        switch QuitPolicy.decide(
            pid: app.pid,
            name: app.name,
            isRegularApp: app.isRegular,
            hasRunningApplication: NSRunningApplication(processIdentifier: app.pid) != nil,
            gamePIDs: Set(detectedGames.map(\.pid)),
            ownPID: getpid()
        ) {
        case let .refuse(refusal):
            // Unreachable from a drawn row (the list already excludes the game and us), but the
            // policy is the authority, so a refusal is said out loud instead of ignored.
            showAlert(title: "Can't quit \(app.name)", text: Self.refusalText(refusal))
        case let .confirm(target):
            guard confirmQuit(app) else { return }
            perform(target)
            watchExit(pid: app.pid, name: app.name)
        }
    }

    @objc private func hideAppThisSession(_ sender: NSMenuItem) {
        guard let app = currentApps[safe: sender.tag] else { return }
        hiddenApps.hideThisSession(app.name)
        renderApps(currentApps.filter { !hiddenApps.isHidden($0.name) })
    }

    @objc private func neverSuggestApp(_ sender: NSMenuItem) {
        guard let app = currentApps[safe: sender.tag] else { return }
        hiddenApps.hideForever(app.name)
        renderApps(currentApps.filter { !hiddenApps.isHidden($0.name) })
    }

    /// Confirmation names the app and what was measured, because that measurement is the reason the
    /// row exists. Everything before this dialog was a decision, never a signal.
    private func confirmQuit(_ app: AppUsage) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit \(app.name)?"
        let cpu = app.cpuPercent.map { String(format: "%.0f %% of a core", $0) } ?? "an unmeasured share of a core"
        alert.informativeText = "It is using \(cpu) and \(ProcUsage.footprintLabel(app.footprintBytes)). GameMode asks it to quit once; unsaved work in that app can be lost."
        alert.addButton(withTitle: "Quit \(app.name)")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func perform(_ target: QuitTarget) {
        switch target {
        case let .app(_, pid):
            NSRunningApplication(processIdentifier: pid)?.terminate()
        case let .process(pid):
            kill(pid, SIGTERM)
        }
    }

    /// One check, five seconds later — not a polling loop. Silence means it quit.
    private func watchExit(pid: Int32, name: String) {
        let started = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + QuitWatch.timeout) { [weak self] in
            MainActor.assumeIsolated { self?.checkExit(pid: pid, name: name, started: started) }
        }
    }

    private func checkExit(pid: Int32, name: String, started: TimeInterval) {
        // A dispatch wake-up may fire slightly early; the five seconds are the deadline, not a hint.
        guard QuitWatch.isOverdue(started: started, now: ProcessInfo.processInfo.systemUptime) else { return }
        // Measured twice on a real quit: `isTerminated` was still false 200 ms after the process
        // was gone (kill → ESRCH), so it can only add false alarms here. The pid probe is the fact.
        guard kill(pid, 0) == 0 else { return }
        showAlert(title: "Still running", text: QuitWatch.stillRunningText(name: name))
    }

    private func showAlert(title: String, text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func refusalText(_ refusal: QuitRefusal) -> String {
        switch refusal {
        case .game: return "That process is a game. GameMode never asks a game to quit."
        case .ownProcess: return "That is GameMode itself."
        case .notARegularApp: return "Only a regular app can be asked to quit."
        }
    }

    private func finishProbe(_ outcome: ProbeOutcome, mode: ProbeMode) {
        probing = false
        self.mode = mode
        window.record(outcome)
        latencyMenuItem?.title = LatencyText.summary(window, mode: mode, target: settings.target)
        renderIcon()
        paint(force: false)
    }

    /// Three cached template images, swapped only when the state changes: idle, armed, and armed
    /// with a failed probe. No animation and no drawing loop.
    ///
    /// Assigning `button.image` invalidates the status item even when it is the same image, and this
    /// runs after every probe: untouched, it measured 0.28 s of CPU per minute (≈0.47 % of a core)
    /// against a 0.15 % armed budget. The state comparison is what keeps the 5 s probe cheap.
    private func renderIcon() {
        guard let button = statusItem?.button else { return }
        let warning = settings.gamingMode && settings.networkEnabled && window.latestFailure != nil
        let state = StatusPresentation.iconState(forGamingMode: settings.gamingMode, warning: warning)
        guard state != iconState else { return }
        iconState = state
        switch state {
        case .warning:
            if warningImage == nil { warningImage = symbolImage(StatusPresentation.symbolName(forGamingMode: true, warning: true)) }
            button.image = warningImage
        case .armed:
            if armedImage == nil { armedImage = symbolImage(StatusPresentation.symbolName(forGamingMode: true)) }
            button.image = armedImage
        case .idle:
            if idleImage == nil { idleImage = symbolImage(StatusPresentation.symbolName(forGamingMode: false)) }
            button.image = idleImage
        }
    }

    /// A template symbol, created once per state and reused.
    private func symbolImage(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func paint(force: Bool) {
        guard let button = statusItem?.button else { return }
        let armed = settings.gamingMode && settings.networkEnabled
        let title = LatencyText.statusItemTitle(latencyMs: window.latest, armed: armed)
        let now = ProcessInfo.processInfo.systemUptime
        guard force || gate.shouldPaint(title, now: now, menuOpen: menuOpen) else { return }
        gate.didPaint(title, now: now)
        button.title = title ?? ""
        statusItem?.length = title == nil ? NSStatusItem.squareLength : 74
        button.setAccessibilityLabel(LatencyText.accessibility(gamingMode: settings.gamingMode, latencyMs: window.latest, armed: armed))
        if ProcessInfo.processInfo.arguments.contains("--print-launch-ms") {
            print(String(format: "PAINT t=%.1f title=\"%@\"", now, title ?? ""))
            fflush(stdout)
        }
    }

    private func runSingleProbeDiagnostic() {
        let host = settings.target
        let (outcome, mode) = probe.probe(host: host)
        switch outcome {
        case let .success(ms):
            print(String(format: "probe host=%@ mode=%@ success ms=%.2f", host, mode.label, ms))
        case let .failure(reason):
            print("probe host=\(host) mode=\(mode.label) failure reason=\(reason)")
        }
        fflush(stdout)
        exit(0)
    }

    /// Diagnostic only, behind --print-launch-ms: exec → status item ready.
    private static func millisecondsSinceExec() -> Double {
        var info = proc_bsdinfo()
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else {
            return -1
        }
        var now = timeval()
        gettimeofday(&now, nil)
        let start = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6
        let current = Double(now.tv_sec) + Double(now.tv_usec) / 1e6
        return (current - start) * 1000
    }
}

private extension Array {
    /// The rows are fixed at five; a submenu tag from a longer previous list must not trap.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
