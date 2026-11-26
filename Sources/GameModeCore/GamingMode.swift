/// M4's state machine. Enabling Gaming Mode scans once, then arms; a disable at any point stops
/// everything, and a scan that was in flight when the user disabled cannot arm the app afterwards.
public enum GamingModeState: Equatable, Sendable {
    case off
    case scanning
    case armed
}

public enum GamingModeEvent: Equatable, Sendable {
    case enable
    case scanFinished
    case disable
}

public enum GamingMode {
    public static func transition(_ state: GamingModeState, on event: GamingModeEvent) -> GamingModeState {
        switch (state, event) {
        case (.off, .enable): .scanning
        case (.off, .scanFinished): .off
        case (.off, .disable): .off
        case (.scanning, .enable): .scanning
        case (.scanning, .scanFinished): .armed
        case (.scanning, .disable): .off
        case (.armed, .enable): .armed
        case (.armed, .scanFinished): .armed
        case (.armed, .disable): .off
        }
    }
}
