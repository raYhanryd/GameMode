import Foundation

/// One process as measured in one pose.
public struct ProcessSample: Equatable, Sendable {
    public let pid: Int32
    public let path: String
    public let argv: [String]
    public let translated: Bool
    public let ticks: CPUTicks
    public let footprint: UInt64
    public let isRegularApp: Bool
    public let appName: String
    public let cpuSeconds: Double

    public init(
        pid: Int32,
        path: String,
        argv: [String] = [],
        translated: Bool = false,
        ticks: CPUTicks = CPUTicks(user: 0, system: 0),
        footprint: UInt64 = 0,
        isRegularApp: Bool = false,
        appName: String = "",
        cpuSeconds: Double = 0
    ) {
        self.pid = pid
        self.path = path
        self.argv = argv
        self.translated = translated
        self.ticks = ticks
        self.footprint = footprint
        self.isRegularApp = isRegularApp
        self.appName = appName
        self.cpuSeconds = cpuSeconds
    }

    public var snapshot: ProcessSnapshot {
        ProcessSnapshot(pid: pid, path: path, argv: argv, translated: translated, cpuSeconds: cpuSeconds)
    }
}

/// Everything the open menu shows, assembled from two poses. Pure, so the whole assembly — which
/// evidence level, which apps, whose CPU — is a test rather than a screenshot.
public struct MenuReport: Equatable, Sendable {
    public let minecraft: GameEvidence?
    public let minecraftName: String?
    public let minecraftTranslated: Bool
    public let robloxRunning: Bool
    public let cpuPercent: Double?
    public let pressure: MemoryPressure
    public let thermal: String
    public let lowPowerMode: Bool
    public let apps: [AppUsage]

    public init(
        minecraft: GameEvidence?,
        minecraftName: String?,
        minecraftTranslated: Bool = false,
        robloxRunning: Bool,
        cpuPercent: Double?,
        pressure: MemoryPressure,
        thermal: String,
        lowPowerMode: Bool = false,
        apps: [AppUsage]
    ) {
        self.minecraft = minecraft
        self.minecraftName = minecraftName
        self.minecraftTranslated = minecraftTranslated
        self.robloxRunning = robloxRunning
        self.cpuPercent = cpuPercent
        self.pressure = pressure
        self.thermal = thermal
        self.lowPowerMode = lowPowerMode
        self.apps = apps
    }

    /// The row names the instance only when a game JVM exists (a launcher-only row has none), and
    /// the Rosetta note is a measured fact about that JVM, so it appears only when `P_TRANSLATED`.
    public var minecraftTitle: String {
        guard let minecraft else { return "Minecraft — not running" }
        var text = minecraft.minecraftText
        if minecraft != .launcherRunning, let minecraftName { text += " · \(minecraftName)" }
        if minecraftTranslated { text += " · Rosetta JVM — x86_64" }
        return text
    }

    public var robloxTitle: String {
        robloxRunning ? "Roblox running" : "Roblox — not running"
    }

    /// The system row. Low Power Mode is named only when it is on: it is a fact macOS reports, and
    /// the row is already three facts long when it is off.
    public var systemTitle: String {
        let cpu = cpuPercent.map { String(format: "CPU %.0f%%", $0) } ?? "CPU —"
        let line = "\(cpu) · Memory \(pressure.label) · \(thermal)"
        return lowPowerMode ? line + " · Low Power Mode" : line
    }

    public static func make(
        firstPose: [ProcessSample],
        secondPose: [ProcessSample],
        elapsed: TimeInterval,
        systemPercent: Double?,
        pressure: MemoryPressure,
        thermal: String,
        ownPID: Int32,
        games: [DetectedGame],
        launcherRunning: Bool,
        worldLoaded: Bool,
        timebaseNumer: UInt32,
        timebaseDenom: UInt32,
        hiddenApps: Set<String> = [],
        limit: Int = 5,
        lowPowerMode: Bool = false
    ) -> MenuReport {
        let minecraft = games.first { $0.kind == .minecraft }
        let evidence: GameEvidence? = if minecraft != nil {
            worldLoaded ? .worldLoaded : .gameJvmStarted
        } else {
            launcherRunning ? .launcherRunning : nil
        }

        var firstTicks: [Int32: CPUTicks] = [:]
        for sample in firstPose { firstTicks[sample.pid] = sample.ticks }

        var excluded: Set<Int32> = [ownPID]
        for game in games { excluded.insert(game.pid) }

        let usages = secondPose.map { sample -> AppUsage in
            let previous = firstTicks[sample.pid] ?? sample.ticks
            let percent = ProcUsage.cpuPercent(
                previous: previous,
                current: sample.ticks,
                elapsed: elapsed,
                numer: timebaseNumer,
                denom: timebaseDenom
            )
            return AppUsage(
                pid: sample.pid,
                name: sample.appName,
                cpuPercent: percent,
                footprintBytes: sample.footprint,
                isRegular: sample.isRegularApp
            )
        }

        return MenuReport(
            minecraft: evidence,
            minecraftName: minecraft.map { $0.displayName + ($0.count > 1 ? " (\($0.count) running)" : "") },
            minecraftTranslated: minecraft?.translated ?? false,
            robloxRunning: games.contains { $0.kind == .roblox },
            cpuPercent: systemPercent,
            pressure: pressure,
            thermal: thermal,
            lowPowerMode: lowPowerMode,
            apps: BackgroundApps.select(usages, excluding: excluded, hidden: hiddenApps, limit: limit)
        )
    }
}

/// Row text for the moment before the first scan has answered. "Not running" would be a guess.
public enum GameRowText {
    public static func checking(_ kind: GameKind) -> String {
        switch kind {
        case .minecraft: return "Minecraft — checking…"
        case .roblox: return "Roblox — checking…"
        }
    }
}
