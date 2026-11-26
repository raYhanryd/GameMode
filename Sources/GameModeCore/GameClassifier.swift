import Foundation

public struct ProcessSnapshot: Equatable {
    public let pid: Int32
    public let path: String
    public let argv: [String]
    public let translated: Bool
    public let cpuSeconds: Double

    public init(pid: Int32, path: String, argv: [String], translated: Bool = false, cpuSeconds: Double = 0) {
        self.pid = pid
        self.path = path
        self.argv = argv
        self.translated = translated
        self.cpuSeconds = cpuSeconds
    }
}

public enum GameKind: String, Equatable {
    case minecraft
    case roblox
}

public struct DetectedGame: Equatable {
    public let kind: GameKind
    public let pid: Int32
    /// The Prism instance's name when the launch arguments carry one; "Roblox" for Roblox.
    public let displayName: String
    /// Prism keeps the game folder either as `minecraft` or `.minecraft` inside the instance, so
    /// both are tried rather than guessing (measured: this machine uses `minecraft/logs/latest.log`).
    public let logPaths: [String]
    public let translated: Bool
    public let count: Int

    public init(
        kind: GameKind,
        pid: Int32,
        displayName: String,
        logPaths: [String],
        translated: Bool,
        count: Int
    ) {
        self.kind = kind
        self.pid = pid
        self.displayName = displayName
        self.logPaths = logPaths
        self.translated = translated
        self.count = count
    }
}

/// The two supported games only. Everything else — Prism's `JavaCheck`, the vanilla launcher,
/// Roblox Studio, installers, the Roblox MenuBar helper — classifies as nothing.
public enum GameClassifier {
    private struct Candidate {
        let game: DetectedGame
        let cpuSeconds: Double
    }

    public static func classify(_ snapshots: [ProcessSnapshot]) -> [DetectedGame] {
        let minecraft = snapshots.compactMap(minecraft(from:))
        let roblox = snapshots.compactMap(roblox(from:))
        return [group(minecraft), group(roblox)].compactMap { $0 }
    }

    public static func isPrismLauncherRunning(_ snapshots: [ProcessSnapshot]) -> Bool {
        snapshots.contains { $0.path.contains("Prism Launcher.app/Contents/MacOS/") }
    }

    private static func minecraft(from snapshot: ProcessSnapshot) -> Candidate? {
        guard (snapshot.path as NSString).lastPathComponent == "java",
              let args = PrismLaunchArgs.parse(snapshot.argv)
        else { return nil }
        let name = args.displayName ?? args.instanceID ?? "Minecraft"
        let root = args.instanceRoot
        return Candidate(game: DetectedGame(
            kind: .minecraft,
            pid: snapshot.pid,
            displayName: name,
            logPaths: root.map { ["\($0)/minecraft/logs/latest.log", "\($0)/.minecraft/logs/latest.log"] } ?? [],
            translated: snapshot.translated,
            count: 1
        ), cpuSeconds: snapshot.cpuSeconds)
    }

    private static func roblox(from snapshot: ProcessSnapshot) -> Candidate? {
        guard snapshot.path.hasSuffix("/Contents/MacOS/RobloxPlayer"),
              !snapshot.path.contains("RobloxStudio"),
              !snapshot.path.contains("Installer")
        else { return nil }
        return Candidate(game: DetectedGame(
            kind: .roblox,
            pid: snapshot.pid,
            displayName: "Roblox",
            logPaths: [],
            translated: snapshot.translated,
            count: 1
        ), cpuSeconds: snapshot.cpuSeconds)
    }

    /// Several instances of one game: the row's subject is the highest cumulative CPU one, the
    /// count says how many exist, and the name stays the busiest instance's own.
    private static func group(_ candidates: [Candidate]) -> DetectedGame? {
        guard let busiest = candidates.max(by: { $0.cpuSeconds < $1.cpuSeconds })?.game else { return nil }
        return DetectedGame(
            kind: busiest.kind,
            pid: busiest.pid,
            displayName: busiest.displayName,
            logPaths: busiest.logPaths,
            translated: busiest.translated,
            count: candidates.count
        )
    }
}

/// Level 3, from the session's own log. `latest.log` is truncated at each launch, so the whole
/// file belongs to this session — and the markers are read in order, because a world is loaded
/// once and then left: a session that joined a server (`Loaded 460 advancements`) and later
/// logged a real `Stopping worker threads` is at the title screen, not in a world. A stop followed
/// by `Started N worker threads` is a resource-pack reload or a portal dimension change, not a
/// leave, so the scan looks one line ahead before believing it.
public enum WorldLoadCheck {
    public static func isLoad(_ line: Substring) -> Bool {
        if line.contains("Preparing spawn area:") { return true }
        if line.contains("Time elapsed:") { return true }
        if line.contains("joined the game") { return true }
        return saysLoadedAdvancements(line)
    }

    /// A resource reload and a dimension change both log `Stopping worker threads` and then this
    /// line, while the player is still in the world. A real leave never does.
    private static func saysStartedWorkerThreads(_ line: Substring) -> Bool {
        guard let started = line.range(of: "Started ") else { return false }
        let rest = line[started.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty else { return false }
        return rest.dropFirst(digits.count).hasPrefix(" worker threads")
    }

    /// Streaming over the log in chunks keeps a 100 MB session from becoming a 100 MB string.
    public struct Scan {
        /// The restart is normally the next line, but voicechat can interleave two lines first.
        /// Measured across 68 logs: 552 pairs adjacent, 2 at line three, and every real leave that
        /// is ever followed by a restart waits at least eight lines and writes a teardown first.
        /// Four lines is therefore a bounded window, not "anywhere later in the log".
        private static let unloadLookahead = 4

        public private(set) var worldLoaded = false
        private var carry = ""
        private var pendingUnload = false
        private var pendingLines = 0

        public init() {}

        public mutating func feed(_ chunk: String) {
            var lines = (carry + chunk).split(separator: "\n", omittingEmptySubsequences: false)
            carry = lines.popLast().map(String.init) ?? ""
            for line in lines { scan(line) }
        }

        /// The last unterminated line still counts, and the answer is the final state. An
        /// unresolved stop at the very end is a stop: nothing after it claims a world.
        public mutating func finish() -> Bool {
            if !carry.isEmpty { scan(Substring(carry)) }
            if pendingUnload { worldLoaded = false }
            pendingUnload = false
            carry = ""
            return worldLoaded
        }

        private mutating func scan(_ line: Substring) {
            if pendingUnload {
                if WorldLoadCheck.saysStartedWorkerThreads(line) {
                    pendingUnload = false
                } else if isLoad(line) || line.hasSuffix("Stopping!") || pendingLines + 1 >= Self.unloadLookahead {
                    pendingUnload = false
                    worldLoaded = false
                } else {
                    pendingLines += 1
                }
            }

            if isLoad(line) {
                worldLoaded = true
            } else if line.hasSuffix("Stopping!") {
                worldLoaded = false
            } else if line.contains("Stopping worker threads") {
                pendingUnload = true
                pendingLines = 0
            }
        }
    }

    /// Level 3 also requires the log to have been written since *this* JVM started: a marker from
    /// yesterday's session must not claim today's game is playing.
    public static func evaluate(logModified: Date?, jvmStarted: Date, worldLoaded: Bool) -> Bool {
        guard let logModified, logModified >= jvmStarted else { return false }
        return worldLoaded
    }

    private static func saysLoadedAdvancements(_ line: Substring) -> Bool {
        guard let loaded = line.range(of: "Loaded ") else { return false }
        let rest = line[loaded.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty, digits != "0" else { return false }
        return rest.dropFirst(digits.count).hasPrefix(" advancement")
    }
}
