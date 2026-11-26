import Foundation

/// Persisted toggles. Only what the app actually uses.
public struct Settings {
    static let gamingModeKey = "gamingMode"
    static let networkEnabledKey = "networkEnabled"
    static let targetKey = "target"
    static let intervalKey = "interval"

    public static let defaultTarget = "1.1.1.1"
    public static let defaultInterval = 5
    public static let allowedIntervals = [1, 2, 5, 10, 30]

    private let store: UserDefaults

    public init(store: UserDefaults = .standard) {
        self.store = store
    }

    public var gamingMode: Bool {
        get { store.bool(forKey: Self.gamingModeKey) }
        nonmutating set { store.set(newValue, forKey: Self.gamingModeKey) }
    }

    /// Gaming Mode is never restored: monitoring only ever starts because the user armed it in this
    /// session, so a launch can never begin with a timer already running.
    public func clearGamingModeAtLaunch() {
        store.set(false, forKey: Self.gamingModeKey)
    }

    /// Off by default: a round trip to one host says nothing about a game server's location, so
    /// nothing is probed until the user turns this on.
    public var networkEnabled: Bool {
        get { store.object(forKey: Self.networkEnabledKey) as? Bool ?? false }
        nonmutating set { store.set(newValue, forKey: Self.networkEnabledKey) }
    }

    public var target: String {
        get {
            let value = (store.string(forKey: Self.targetKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? Self.defaultTarget : value
        }
        nonmutating set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            store.set(value.isEmpty ? Self.defaultTarget : value, forKey: Self.targetKey)
        }
    }

    /// Only cadences the menu offers; anything else falls back to the default.
    public var interval: Int {
        get {
            let value = store.integer(forKey: Self.intervalKey)
            return Self.allowedIntervals.contains(value) ? value : Self.defaultInterval
        }
        nonmutating set {
            store.set(Self.allowedIntervals.contains(newValue) ? newValue : Self.defaultInterval, forKey: Self.intervalKey)
        }
    }
}
