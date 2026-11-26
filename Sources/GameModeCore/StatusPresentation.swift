/// What the status item shows: nothing measured yet (idle), armed, or armed and failing. The state is
/// what the app compares against, so an unchanged image is never assigned twice.
public enum StatusIconState: Equatable, Sendable {
    case idle
    case armed
    case warning
}

/// Pure presentation strings for the status item. No AppKit import: this stays testable.
public enum StatusPresentation {
    /// Three states, all template SF Symbols created once: idle, armed, and an armed probe that
    /// failed. A warning only exists when something is probing, so Gaming Mode off never shows one.
    public static func iconState(forGamingMode on: Bool, warning: Bool) -> StatusIconState {
        guard on else { return .idle }
        return warning ? .warning : .armed
    }

    public static func symbolName(forGamingMode on: Bool, warning: Bool = false) -> String {
        switch iconState(forGamingMode: on, warning: warning) {
        case .idle: return "gamecontroller"
        case .armed: return "gamecontroller.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    /// The mode alone. An armed probe's label adds its number (or that it had no response) in
    /// `LatencyText.accessibility`, so that sentence lives in one place.
    public static func accessibilityLabel(forGamingMode on: Bool) -> String {
        on ? "GameMode, Gaming Mode on" : "GameMode, Gaming Mode off"
    }
}
