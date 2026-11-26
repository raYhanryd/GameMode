import Foundation

public struct AppUsage: Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public let cpuPercent: Double?
    public let footprintBytes: UInt64
    public let isRegular: Bool

    public init(pid: Int32, name: String, cpuPercent: Double?, footprintBytes: UInt64, isRegular: Bool) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
        self.isRegular = isRegular
    }
}

public enum BackgroundApps {
    /// Regular foreground apps only, never the game or us, sorted by CPU then footprint.
    public static func select(
        _ apps: [AppUsage],
        excluding: Set<Int32>,
        hidden: Set<String>,
        limit: Int = 5
    ) -> [AppUsage] {
        apps
            .filter { $0.isRegular && !excluding.contains($0.pid) }
            .filter { !hidden.contains($0.name.lowercased()) }
            .sorted { lhs, rhs in
                let left = lhs.cpuPercent ?? -1
                let right = rhs.cpuPercent ?? -1
                if left != right { return left > right }
                if lhs.footprintBytes != rhs.footprintBytes { return lhs.footprintBytes > rhs.footprintBytes }
                return lhs.name < rhs.name
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

}
