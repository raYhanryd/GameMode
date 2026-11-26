import Foundation

/// Two scopes, deliberately separate: "Hide this session" lives in memory, "Never suggest" is
/// persisted. Names are matched case-insensitively, the same way the app list filters them.
public struct HiddenApps {
    static let neverSuggestKey = "neverSuggest"

    private let store: UserDefaults
    private var session: Set<String> = []

    public init(store: UserDefaults = .standard) {
        self.store = store
    }

    public var neverSuggest: Set<String> {
        Set((store.stringArray(forKey: Self.neverSuggestKey) ?? []).map(Self.normalized))
    }

    public var hidden: Set<String> {
        neverSuggest.union(session)
    }

    public func isHidden(_ name: String) -> Bool {
        hidden.contains(Self.normalized(name))
    }

    public mutating func hideThisSession(_ name: String) {
        session.insert(Self.normalized(name))
    }

    public mutating func hideForever(_ name: String) {
        let key = Self.normalized(name)
        session.remove(key)
        store.set(Array(neverSuggest.union([key])).sorted(), forKey: Self.neverSuggestKey)
    }

    /// Undo both scopes. "Never suggest" is the only persisted, otherwise irreversible state the
    /// app can put a row in, which is why the menu offers a way back.
    public mutating func forgetAll() {
        session.removeAll()
        store.removeObject(forKey: Self.neverSuggestKey)
    }

    public static func normalized(_ name: String) -> String {
        name.lowercased()
    }
}
