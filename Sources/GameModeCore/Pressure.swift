import Foundation

/// `kern.memorystatus_vm_pressure_level`. There is no honest "RAM used %" to show instead:
/// swap stayed flat through a measured WARN → NORMAL change and free pages read 60–77 MB while
/// the kernel reported NORMAL.
public enum MemoryPressure: String, Equatable, Sendable {
    case normal
    case warning
    case critical
    case unknown
    case unavailable

    public static func from(sysctlLevel: Int32?) -> MemoryPressure {
        switch sysctlLevel {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        case nil: return .unavailable
        default: return .unknown
        }
    }

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "WARN"
        case .critical: return "CRITICAL"
        case .unknown: return "Unknown"
        case .unavailable: return "Unavailable"
        }
    }
}

/// A coarse energy hint from macOS, not a throttling sensor — the wording must say so.
public enum Thermal {
    public static func label(rawValue: Int) -> String {
        switch rawValue {
        case 0: return "Nominal"
        case 1: return "Fair"
        case 2: return "Serious"
        case 3: return "Critical"
        default: return "Unknown"
        }
    }

    public static func summary(rawValue: Int) -> String {
        "Thermal \(label(rawValue: rawValue)) (macOS reports)"
    }
}
