/// Which work is allowed to run in the current state. Pure, so "no timer when Gaming Mode is
/// off" is a test rather than a comment.
public struct MonitoringPlan: Equatable {
    public let probeLatency: Bool
    public let menuDetail: Bool

    public init(probeLatency: Bool, menuDetail: Bool) {
        self.probeLatency = probeLatency
        self.menuDetail = menuDetail
    }

    public var timerCount: Int { probeLatency ? 1 : 0 }

    public static func make(gamingMode: Bool, networkEnabled: Bool, menuOpen: Bool) -> MonitoringPlan {
        guard gamingMode else { return MonitoringPlan(probeLatency: false, menuDetail: false) }
        return MonitoringPlan(probeLatency: networkEnabled, menuDetail: menuOpen)
    }
}
