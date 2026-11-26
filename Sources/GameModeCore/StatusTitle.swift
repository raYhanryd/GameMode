import Foundation

/// Menu bar text and the menu's latency row. Numbers never degrade to "0 ms", and a failure says
/// which failure it was.
public enum LatencyText {
    /// `nil` means icon-only: monitoring is off, so the item carries no number.
    public static func statusItemTitle(latencyMs: Double?, armed: Bool) -> String? {
        guard armed else { return nil }
        return "● " + milliseconds(latencyMs)
    }

    public static func milliseconds(_ latencyMs: Double?) -> String {
        guard let latencyMs else { return "— ms" }
        return String(format: "%ld ms", Int(latencyMs.rounded()))
    }

    public static func failureReason(_ failure: ProbeFailure, target: String) -> String {
        switch failure {
        case .timeout:
            return "no reply within 1 s"
        case .unresolved:
            return target.isEmpty ? "can't resolve the target" : "can't resolve \(target)"
        case let .socket(code):
            return "socket error \(code): \(String(cString: strerror(code)))"
        case .badReply:
            return "unexpected reply"
        }
    }

    public static func summary(_ window: LatencyWindow, mode: ProbeMode, target: String = "") -> String {
        // The host is named on every row that carries a number: a latency figure without its target
        // is unreadable in a menu that also mentions games and servers.
        let channel = target.isEmpty ? mode.label : "\(mode.label) · \(target)"
        guard window.attempts > 0 else { return "\(channel) · no probes yet" }
        let loss = Int((window.loss * 100).rounded())
        if let failure = window.latestFailure {
            return "\(mode.label) · \(failureReason(failure, target: target)) · loss \(loss)%"
        }
        let average = window.average.map { String(Int($0.rounded())) } ?? "—"
        let minimum = window.minimum.map { String(Int($0.rounded())) } ?? "—"
        let maximum = window.maximum.map { String(Int($0.rounded())) } ?? "—"
        return "\(channel) · \(milliseconds(window.latest)) · avg \(average) · min \(minimum) · max \(maximum) · loss \(loss)%"
    }

    /// `armed` is false when latency monitoring is off: then there is no probe to answer, so the
    /// label must not claim "no response".
    public static func accessibility(gamingMode: Bool, latencyMs: Double?, armed: Bool = true) -> String {
        // Without an armed probe there is nothing to report beyond the mode itself, and the mode
        // labels live in one place.
        guard armed else { return StatusPresentation.accessibilityLabel(forGamingMode: gamingMode) }
        let state = gamingMode ? "Gaming Mode on" : "Gaming Mode off"
        guard let latencyMs else { return "GameMode, \(state), no response" }
        return "GameMode, \(state), latency \(Int(latencyMs.rounded())) milliseconds"
    }
}

/// A repaint measured ≈12 ms, so a number may only replace the item when it changed *and* the
/// floor passed — and never while the menu is open, because the menu covers the item.
/// The floor is 30 s, not 15 s: at 15 s the armed state measured 0.21 % of a core against a
/// 0.15 % budget, and repainting is the only cost large enough to explain it (`PERFORMANCE_BUDGET.md` §6 rung 1).
public struct TitleGate {
    public let minimumInterval: TimeInterval

    private var lastPaint: TimeInterval = -.infinity
    private var lastTitle: String?

    public init(minimumInterval: TimeInterval = 30) {
        self.minimumInterval = minimumInterval
    }

    public mutating func shouldPaint(_ title: String?, now: TimeInterval, menuOpen: Bool) -> Bool {
        guard let title, !menuOpen, title != lastTitle else { return false }
        return now - lastPaint >= minimumInterval
    }

    public mutating func didPaint(_ title: String?, now: TimeInterval) {
        lastTitle = title
        lastPaint = now
    }
}
