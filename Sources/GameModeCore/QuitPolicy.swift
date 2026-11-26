import Foundation

/// A quit target is a confirmed graceful action, never a force. The caller shows a dialog naming
/// the app first; AppKit's `terminate()` is preferred when it knows the process, otherwise the pid
/// gets `SIGTERM`. There is deliberately no `SIGKILL` path.
public enum QuitTarget: Equatable, Sendable {
    case app(name: String, pid: Int32)
    case process(pid: Int32)
}

public enum QuitRefusal: Equatable, Sendable {
    case game(pid: Int32)
    case ownProcess
    case notARegularApp
}

public enum QuitDecision: Equatable, Sendable {
    case confirm(QuitTarget)
    case refuse(QuitRefusal)
}

public enum QuitPolicy {
    /// A detected game is never a valid target, even if some other rule would also refuse it.
    /// Everything that survives the refusal is still only a *decision*: confirmation comes first.
    public static func decide(
        pid: Int32,
        name: String,
        isRegularApp: Bool,
        hasRunningApplication: Bool,
        gamePIDs: Set<Int32>,
        ownPID: Int32
    ) -> QuitDecision {
        if gamePIDs.contains(pid) { return .refuse(.game(pid: pid)) }
        if pid == ownPID { return .refuse(.ownProcess) }
        guard isRegularApp else { return .refuse(.notARegularApp) }
        return .confirm(hasRunningApplication ? .app(name: name, pid: pid) : .process(pid: pid))
    }
}

/// After confirming, give the app five seconds. If it is still alive, the menu says it did not quit;
/// nothing escalates and no second signal is sent.
public enum QuitWatch {
    public static let timeout: TimeInterval = 5

    public static func isOverdue(started: TimeInterval, now: TimeInterval) -> Bool {
        now - started >= timeout
    }

    /// The app is still there after five seconds. That is the whole finding — one graceful request
    /// went out and nothing escalates — so the sentence says what happened and where to go next.
    public static func stillRunningText(name: String) -> String {
        "\(name) didn't quit — quit it from its own menu."
    }
}
