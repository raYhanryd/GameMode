import Foundation

/// When the cached address may be reused. Resolving is not free: a per-probe `getaddrinfo`
/// measured +8 MB and 42× the CPU during the spike, so it happens here, once per 5 minutes.
public struct TargetResolvePolicy: Equatable {
    public let ttl: TimeInterval
    public let failureLimit: Int

    private var resolvedAt: TimeInterval?
    private var consecutiveFailures = 0

    public init(ttl: TimeInterval = 300, failureLimit: Int = 3) {
        self.ttl = ttl
        self.failureLimit = max(1, failureLimit)
    }

    public mutating func needsResolve(now: TimeInterval) -> Bool {
        guard let resolvedAt else { return true }
        return consecutiveFailures >= failureLimit || now - resolvedAt >= ttl
    }

    public mutating func recordResolved(now: TimeInterval) {
        resolvedAt = now
        consecutiveFailures = 0
    }

    public mutating func recordProbeSuccess() {
        consecutiveFailures = 0
    }

    public mutating func recordProbeFailure() {
        consecutiveFailures += 1
    }
}
