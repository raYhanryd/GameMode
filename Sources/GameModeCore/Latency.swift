import Foundation

/// One's-complement checksum (RFC 1071), as ICMP uses it.
public enum ICMPChecksum {
    public static func compute(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum &+= (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum &+= UInt32(bytes[index]) << 8 }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) &+ (sum >> 16) }
        return ~UInt16(sum)
    }
}

/// Echo request as macOS expects it on an unprivileged `SOCK_DGRAM` ICMP socket.
public enum EchoRequest {
    public static let defaultPayloadSize = 8

    /// `id` stays 0: the kernel rewrites it on every send, so a fixed value would never match.
    public static let id: UInt16 = 0

    public static func build(seq: UInt16, payloadSize: Int = defaultPayloadSize) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 8 + max(0, payloadSize))
        packet[0] = 8 // echo request
        packet[4] = UInt8(id >> 8)
        packet[5] = UInt8(id & 0xFF)
        packet[6] = UInt8(seq >> 8)
        packet[7] = UInt8(seq & 0xFF)
        for i in 0..<max(0, payloadSize) { packet[8 + i] = UInt8(0x40 + (i & 0x3F)) }
        let checksum = ICMPChecksum.compute(packet)
        packet[2] = UInt8(checksum >> 8)
        packet[3] = UInt8(checksum & 0xFF)
        return packet
    }
}

public enum EchoReply {
    public struct Fields: Equatable {
        public let type: UInt8
        public let code: UInt8
        public let seq: UInt16
        public let payloadLength: Int
    }

    /// `recv` on a `SOCK_DGRAM` ICMP socket returns the IPv4 header on macOS (measured: 20 B),
    /// while some paths omit it. Both shapes are accepted; anything else is rejected.
    public static func icmpOffset(_ packet: [UInt8]) -> Int? {
        guard let first = packet.first else { return nil }
        guard first >> 4 == 4 else { return 0 }
        let headerLength = Int(first & 0x0F) * 4
        guard headerLength >= 20, packet.count >= headerLength else { return nil }
        return headerLength
    }

    public static func fields(_ packet: [UInt8]) -> Fields? {
        guard let offset = icmpOffset(packet), packet.count >= offset + 8 else { return nil }
        let seq = UInt16(packet[offset + 6]) << 8 | UInt16(packet[offset + 7])
        return Fields(
            type: packet[offset],
            code: packet[offset + 1],
            seq: seq,
            payloadLength: packet.count - offset - 8
        )
    }

    /// Only a reply of the expected type, code, sequence and payload size counts. A stale reply
    /// from an earlier probe, or a foreign one padded differently, is a failure, never a latency.
    public static func matches(
        _ packet: [UInt8],
        seq: UInt16,
        payloadSize: Int = EchoRequest.defaultPayloadSize
    ) -> Bool {
        guard let fields = fields(packet) else { return false }
        return fields.type == 0
            && fields.code == 0
            && fields.seq == seq
            && fields.payloadLength == payloadSize
    }
}

/// Why a probe produced no latency. The menu names the one that happened; they are never merged
/// into a single "failed".
public enum ProbeFailure: Equatable {
    case timeout
    case unresolved
    case socket(Int32)
    case badReply
}

public enum ProbeOutcome: Equatable {
    case success(ms: Double)
    case failure(ProbeFailure)
}

public enum ProbeMode: String, Equatable {
    case icmp
    case tcp

    /// TCP timing is never called "ping": it measures a connect, not an echo.
    public var label: String {
        switch self {
        case .icmp: return "ICMP echo"
        case .tcp: return "TCP connect"
        }
    }
}

/// Fixed-size ring of the last `capacity` outcomes. Timeouts are losses, never 0 ms.
public struct LatencyWindow {
    public let capacity: Int
    private var outcomes: [ProbeOutcome] = []

    public init(capacity: Int = 20) {
        self.capacity = max(1, capacity)
    }

    public mutating func record(_ outcome: ProbeOutcome) {
        outcomes.append(outcome)
        if outcomes.count > capacity { outcomes.removeFirst(outcomes.count - capacity) }
    }

    public var attempts: Int { outcomes.count }

    public var losses: Int {
        outcomes.reduce(into: 0) { count, outcome in
            if case .failure = outcome { count += 1 }
        }
    }

    public var loss: Double {
        attempts == 0 ? 0 : Double(losses) / Double(attempts)
    }

    private var successes: [Double] {
        outcomes.compactMap { outcome in
            if case let .success(ms) = outcome { return ms }
            return nil
        }
    }

    /// The newest outcome's latency — nil when the newest probe failed or nothing ran yet.
    public var latest: Double? {
        guard case let .success(ms) = outcomes.last else { return nil }
        return ms
    }

    /// Why the newest probe failed, nil when it succeeded or nothing ran yet.
    public var latestFailure: ProbeFailure? {
        guard case let .failure(reason) = outcomes.last else { return nil }
        return reason
    }

    public var average: Double? {
        let values = successes
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    public var minimum: Double? { successes.min() }
    public var maximum: Double? { successes.max() }
}
