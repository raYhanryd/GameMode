import Darwin
import Foundation
import GameModeCore

/// One target, one socket, one cached address. The caller keeps every call on a single serial
/// queue, which is why this is `@unchecked Sendable` rather than a lock around the socket.
final class LatencyProbe: @unchecked Sendable {
    private var policy = TargetResolvePolicy()
    private var address: sockaddr_in?
    private var fd: Int32 = -1
    private var tcpMode = false
    private var sequence: UInt16 = 0

    private static let timeoutMs: Int32 = 1000
    private static let tcpPort: UInt16 = 443

    var mode: ProbeMode { tcpMode ? .tcp : .icmp }

    func probe(host: String) -> (ProbeOutcome, ProbeMode) {
        let now = ProcessInfo.processInfo.systemUptime
        if address == nil || policy.needsResolve(now: now) {
            guard let resolved = Self.resolve(host) else {
                policy.recordProbeFailure()
                return (.failure(.unresolved), mode)
            }
            address = resolved
            policy.recordResolved(now: now)
            closeSocket()
        }
        guard let target = address else { return (.failure(.unresolved), mode) }

        let outcome = tcpMode ? tcpProbe(target) : icmpProbe(target)
        switch outcome {
        case .success: policy.recordProbeSuccess()
        case .failure: policy.recordProbeFailure()
        }
        return (outcome, mode)
    }

    /// Diagnostic only: force the TCP path so it can be exercised without first losing ICMP.
    func useTCPForDiagnostics() {
        tcpMode = true
    }

    /// Called when monitoring stops: no socket and no cached address are kept while off.
    func reset() {
        closeSocket()
        address = nil
        policy = TargetResolvePolicy()
        sequence = 0
    }

    private func closeSocket() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    private func icmpProbe(_ target: sockaddr_in) -> ProbeOutcome {
        if fd < 0 {
            let socketFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard socketFD >= 0 else {
                if errno == EPERM || errno == EACCES {
                    // ICMP refused: measure a TCP connect instead, and say so in the menu.
                    tcpMode = true
                    return tcpProbe(target)
                }
                return .failure(.socket(errno))
            }
            var connectTo = target
            let connected = withUnsafePointer(to: &connectTo) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else {
                let code = errno
                close(socketFD)
                return .failure(.socket(code))
            }
            fd = socketFD
        }

        sequence &+= 1
        let packet = EchoRequest.build(seq: sequence)
        let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let sent = packet.withUnsafeBytes { send(fd, $0.baseAddress, packet.count, 0) }
        guard sent > 0 else { return .failure(.socket(errno)) }

        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, Self.timeoutMs)
        if ready == 0 { return .failure(.timeout) }
        guard ready > 0 else { return .failure(.socket(errno)) }

        var buffer = [UInt8](repeating: 0, count: 1500)
        let received = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        let finished = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if received < 0 { return .failure(.socket(errno)) }
        guard received > 0 else { return .failure(.badReply) }

        let reply = Array(buffer[0..<Int(received)])
        guard EchoReply.matches(reply, seq: sequence) else { return .failure(.badReply) }
        return .success(ms: Double(finished - started) / 1_000_000)
    }

    private func tcpProbe(_ target: sockaddr_in) -> ProbeOutcome {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return .failure(.socket(errno)) }
        defer { close(socketFD) }

        let flags = fcntl(socketFD, F_GETFL, 0)
        _ = fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)

        var address = target
        address.sin_port = Self.tcpPort.bigEndian
        let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 {
            return .success(ms: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1_000_000)
        }
        guard errno == EINPROGRESS else { return .failure(.socket(errno)) }

        var descriptor = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&descriptor, 1, Self.timeoutMs)
        if ready == 0 { return .failure(.timeout) }
        guard ready > 0 else { return .failure(.socket(errno)) }

        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else {
            return .failure(.socket(errno))
        }
        guard socketError == 0 else { return .failure(.socket(socketError)) }
        return .success(ms: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1_000_000)
    }

    private static func resolve(_ host: String) -> sockaddr_in? {
        var hints = addrinfo(
            ai_flags: AI_ADDRCONFIG,
            ai_family: AF_INET,
            ai_socktype: SOCK_DGRAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &results) == 0, let first = results else { return nil }
        defer { freeaddrinfo(results) }
        guard let raw = first.pointee.ai_addr else { return nil }
        return raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }
}
