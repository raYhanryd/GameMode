import Foundation

/// The Prism-launched JVM's argv, as measured in `SPIKE.md` §2 (argc=9, instance id with a space,
/// `EntryPoint` last, dock name `"Prism Launcher (Cracked): …"`).
public struct PrismLaunchArgs: Equatable {
    public static let entryPoint = "org.prismlauncher.EntryPoint"

    public let instanceID: String?
    /// `…/instances/<id>` — the log lives at `<root>/logs/latest.log`.
    public let instanceRoot: String?
    public let displayName: String?

    public static func isPrismGame(_ argv: [String]) -> Bool {
        argv.last == entryPoint
    }

    public static func parse(_ argv: [String]) -> PrismLaunchArgs? {
        guard isPrismGame(argv), let path = libraryPath(argv) else { return nil }
        let parts = instanceParts(path)
        return PrismLaunchArgs(instanceID: parts?.id, instanceRoot: parts?.root, displayName: dockName(argv))
    }

    private static func libraryPath(_ argv: [String]) -> String? {
        let prefix = "-Djava.library.path="
        return argv.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    /// `<root>/instances/<id>/natives` → the id and the root, read once.
    private static func instanceParts(_ path: String) -> (id: String, root: String)? {
        guard let instances = path.range(of: "/instances/", options: .backwards),
              let natives = path.range(of: "/natives", options: .backwards),
              natives.lowerBound > instances.upperBound
        else { return nil }
        let id = String(path[instances.upperBound..<natives.lowerBound])
        guard !id.isEmpty else { return nil }
        return (id, String(path[..<natives.lowerBound]))
    }

    /// The dock name's prefix is a build constant (`Prism Launcher (Cracked)` here), so only the
    /// part after the first ": " is the instance's name. Quotes may be literal bytes or absent.
    private static func dockName(_ argv: [String]) -> String? {
        let prefix = "-Xdock:name="
        guard var value = argv.first(where: { $0.hasPrefix(prefix) }).map({ String($0.dropFirst(prefix.count)) }) else {
            return nil
        }
        if value.hasPrefix("\"") { value.removeFirst() }
        if value.hasSuffix("\"") { value.removeLast() }
        guard let separator = value.range(of: ": ") else { return value.isEmpty ? nil : value }
        let name = String(value[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// Only the last two of these may be shown as anything other than "started".
public enum GameEvidence: Int, Comparable, Equatable, Sendable {
    case launcherRunning = 0
    case gameJvmStarted = 1
    case worldLoaded = 2

    public static func < (lhs: GameEvidence, rhs: GameEvidence) -> Bool { lhs.rawValue < rhs.rawValue }

    /// "Minecraft playing" is reserved for level 3; anything less says "started" or "running".
    public var minecraftText: String {
        switch self {
        case .launcherRunning: return "Prism Launcher running — no game JVM"
        case .gameJvmStarted: return "Minecraft started"
        case .worldLoaded: return "Minecraft playing"
        }
    }

    public var saysPlaying: Bool { self == .worldLoaded }
}
