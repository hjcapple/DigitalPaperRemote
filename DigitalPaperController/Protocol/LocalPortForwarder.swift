import Foundation
import Darwin

/// Lightweight in-process TCP port forwarder (`127.0.0.1:<ephemeral>` -> remote IPv6 scoped / IPv4 / hostname)
/// modeled on Sony's `mw-port-fwdr`, eliminating URLSession IPv6 zone-ID (`%enX`) & SNI issues on macOS.
public final class LocalPortForwarder: @unchecked Sendable {
    private static let ignoreSigPipeOnce: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    public let remoteHost: String
    public let remotePort: UInt16
    public let bsdInterface: String?
    public private(set) var localPort: UInt16 = 0

    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var isStopped = false

    public init(remoteHost: String, remotePort: UInt16, bsdInterface: String?) {
        _ = Self.ignoreSigPipeOnce
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.bsdInterface = bsdInterface
    }

    deinit {
        stop()
    }

    public func start() throws -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EADDRINUSE)
        }

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        let assignedPort = UInt16(bigEndian: boundAddr.sin_port)
        lock.lock()
        self.listenFD = fd
        self.localPort = assignedPort
        self.isStopped = false
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(serverFD: fd)
        }

        return assignedPort
    }

    public func stop() {
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        isStopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func acceptLoop(serverFD: Int32) {
        while true {
            lock.lock()
            let stopped = isStopped
            lock.unlock()
            if stopped { break }

            var clientAddr = sockaddr_storage()
            var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(serverFD, $0, &addrLen)
                }
            }

            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }

            configureSocketOptions(clientFD)
            let targetHost = remoteHost
            let targetPort = remotePort
            let iface = bsdInterface

            DispatchQueue.global(qos: .userInitiated).async {
                Self.handleClient(clientFD: clientFD, remoteHost: targetHost, remotePort: targetPort, bsdInterface: iface)
            }
        }
    }

    private func configureSocketOptions(_ fd: Int32) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func handleClient(clientFD: Int32, remoteHost: String, remotePort: UInt16, bsdInterface: String?) {
        guard let upstreamFD = connectUpstream(host: remoteHost, port: remotePort, bsdInterface: bsdInterface) else {
            Darwin.close(clientFD)
            return
        }

        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            pump(from: clientFD, to: upstreamFD)
            Darwin.shutdown(upstreamFD, SHUT_WR)
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            pump(from: upstreamFD, to: clientFD)
            Darwin.shutdown(clientFD, SHUT_WR)
            group.leave()
        }

        group.wait()
        Darwin.close(clientFD)
        Darwin.close(upstreamFD)
    }

    private static func connectUpstream(host: String, port: UInt16, bsdInterface: String?) -> Int32? {
        // Case 1: Scoped or plain IPv6 literal
        var in6 = in6_addr()
        let cleanHost: String
        let explicitScope: String?
        if let pct = host.firstIndex(of: "%") {
            cleanHost = String(host[..<pct])
            explicitScope = String(host[host.index(after: pct)...])
        } else {
            cleanHost = host
            explicitScope = bsdInterface
        }

        if inet_pton(AF_INET6, cleanHost, &in6) == 1 {
            guard isLocalOnlyIPv6(in6) else { return nil }
            let fd = Darwin.socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { return nil }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr6 = sockaddr_in6()
            addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr6.sin6_family = sa_family_t(AF_INET6)
            addr6.sin6_port = port.bigEndian
            addr6.sin6_addr = in6
            if let scope = explicitScope, !scope.isEmpty {
                addr6.sin6_scope_id = if_nametoindex(scope)
                bindSocketToInterface(fd: fd, family: AF_INET6, bsdInterface: scope)
            }

            if connectWithTimeout(fd: fd, sockaddrPtr: &addr6, len: socklen_t(MemoryLayout<sockaddr_in6>.size), timeoutSec: 4.0) {
                return fd
            }
            Darwin.close(fd)
            return nil
        }

        // Case 2: Hostname or IPv4 via getaddrinfo (strictly restricted to private/link-local LAN addresses — never public cellular IPs)
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var resPtr: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        guard getaddrinfo(cleanHost, portStr, &hints, &resPtr) == 0, let first = resPtr else {
            return nil
        }
        defer { freeaddrinfo(resPtr) }

        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let info = cur?.pointee {
            if let aiAddr = info.ai_addr, isLocalOnlySockaddr(aiAddr, family: info.ai_family) {
                let fd = Darwin.socket(info.ai_family, info.ai_socktype, info.ai_protocol)
                if fd >= 0 {
                    var yes: Int32 = 1
                    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
                    bindSocketToInterface(fd: fd, family: info.ai_family, bsdInterface: explicitScope)
                    if connectRawWithTimeout(fd: fd, sa: aiAddr, len: info.ai_addrlen, timeoutSec: 4.0) {
                        return fd
                    }
                    Darwin.close(fd)
                }
            }
            cur = info.ai_next
        }
        return nil
    }

    private static func isLocalOnlySockaddr(_ sa: UnsafePointer<sockaddr>, family: Int32) -> Bool {
        if family == AF_INET {
            let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
            // RFC 1918 private (10/8, 172.16/12, 192.168/16), link-local (169.254/16), CLAT (192.0.0.0/29)
            if (ip & 0xFF000000) == 0x0A000000 { return true }
            if (ip & 0xFFF00000) == 0xAC100000 { return true }
            if (ip & 0xFFFF0000) == 0xC0A80000 { return true }
            if (ip & 0xFFFF0000) == 0xA9FE0000 { return true }
            if (ip & 0xFFFFFFF8) == 0xC0000000 { return true }
            return false
        } else if family == AF_INET6 {
            let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
            return isLocalOnlyIPv6(sin6.sin6_addr)
        }
        return false
    }

    private static func isLocalOnlyIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        return withUnsafeBytes(of: &copy) { raw in
            guard raw.count >= 2 else { return false }
            let b0 = raw[0]
            let b1 = raw[1]
            // Link-local fe80::/10 or Unique Local fc00::/7
            if b0 == 0xFE && (b1 & 0xC0) == 0x80 { return true }
            if (b0 & 0xFE) == 0xFC { return true }
            return false
        }
    }

    private static func bindSocketToInterface(fd: Int32, family: Int32, bsdInterface: String?) {
        guard let iface = bsdInterface, !iface.isEmpty else { return }
        var idx = if_nametoindex(iface)
        guard idx != 0 else { return }
        if family == AF_INET {
            _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
        } else if family == AF_INET6 {
            _ = setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
        }
    }

    private static func connectWithTimeout<T>(fd: Int32, sockaddrPtr: inout T, len: socklen_t, timeoutSec: Double) -> Bool {
        withUnsafePointer(to: &sockaddrPtr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connectRawWithTimeout(fd: fd, sa: sa, len: len, timeoutSec: timeoutSec)
            }
        }
    }

    private static func connectRawWithTimeout(fd: Int32, sa: UnsafePointer<sockaddr>, len: socklen_t, timeoutSec: Double) -> Bool {
        let origFlags = fcntl(fd, F_GETFL, 0)
        guard origFlags >= 0 else { return false }
        _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

        let rc = Darwin.connect(fd, sa, len)
        if rc == 0 {
            _ = fcntl(fd, F_SETFL, origFlags)
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, Int32(timeoutSec * 1000))
        guard ready > 0 else { return false }

        var soErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen) == 0, soErr == 0 else {
            return false
        }

        _ = fcntl(fd, F_SETFL, origFlags)
        return true
    }

    private static func pump(from srcFD: Int32, to dstFD: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let nRead = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(srcFD, base, ptr.count, 0)
            }
            if nRead < 0 {
                if errno == EINTR { continue }
                break
            }
            if nRead == 0 {
                break
            }

            var offset = 0
            var failed = false
            while offset < nRead {
                let nSent = buffer.withUnsafeBytes { ptr -> Int in
                    guard let base = ptr.baseAddress else { return -1 }
                    return Darwin.send(dstFD, base.advanced(by: offset), nRead - offset, 0)
                }
                if nSent < 0 {
                    if errno == EINTR { continue }
                    failed = true
                    break
                }
                if nSent == 0 {
                    failed = true
                    break
                }
                offset += nSent
            }
            if failed { break }
        }
    }
}
