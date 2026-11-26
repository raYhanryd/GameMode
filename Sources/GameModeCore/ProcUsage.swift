import Foundation

public struct CPUTicks: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64

    public init(user: UInt64, system: UInt64) {
        self.user = user
        self.system = system
    }
}

public struct CPULoad: Equatable {
    public let busy: UInt64
    public let total: UInt64

    public init(busy: UInt64, total: UInt64) {
        self.busy = busy
        self.total = total
    }
}

public enum ProcUsage {
    /// Whole-machine busy share between two `host_cpu_load_info` samples.
    public static func percent(previous: CPULoad, current: CPULoad) -> Double? {
        guard current.total >= previous.total, current.busy >= previous.busy else { return nil }
        let total = current.total - previous.total
        guard total > 0 else { return nil }
        return Double(current.busy - previous.busy) / Double(total) * 100
    }

    /// `rusage` on Darwin reports Mach absolute-time ticks, not nanoseconds: 125/3 ≈ 41.6667 ns
    /// each on this machine. Reading them as nanoseconds under-reports by ~42× (measured in M0).
    public static func ticksToSeconds(_ ticks: UInt64, numer: UInt32, denom: UInt32) -> Double {
        guard denom != 0 else { return 0 }
        return Double(ticks) * Double(numer) / Double(denom) / 1_000_000_000
    }

    /// Percent of one core between two samples. `nil` when there is no usable baseline: no elapsed
    /// time, or counters that went backwards (a pid that was reused between samples).
    public static func cpuPercent(
        previous: CPUTicks,
        current: CPUTicks,
        elapsed: TimeInterval,
        numer: UInt32,
        denom: UInt32
    ) -> Double? {
        guard elapsed > 0, current.user >= previous.user, current.system >= previous.system else { return nil }
        let busyTicks = (current.user - previous.user) + (current.system - previous.system)
        guard busyTicks > 0 else { return 0 }
        return ticksToSeconds(busyTicks, numer: numer, denom: denom) / elapsed * 100
    }

    /// The same ledger Activity Monitor shows (`ri_phys_footprint`), not RSS.
    public static func footprintLabel(_ bytes: UInt64) -> String {
        if bytes >= 1_000_000_000 { return String(format: "%.1f GB", Double(bytes) / 1_000_000_000) }
        if bytes >= 1_000_000 { return String(format: "%.0f MB", Double(bytes) / 1_000_000) }
        return String(format: "%.0f KB", Double(bytes) / 1_000)
    }
}
