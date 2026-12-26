import Foundation
import Darwin
#if os(macOS)
import IOKit
import IOKit.usb
#endif

public struct DPTConnectionEndpoint: Equatable, Sendable, Identifiable, Hashable {
    public enum Transport: String, Sendable {
        case usb = "USB"
        case wifi = "Wi-Fi"
        case hotspot = "Hotspot"

        public var localizedName: String {
            switch self {
            case .usb:
                return String(localized: "USB")
            case .wifi:
                return String(localized: "Wi-Fi")
            case .hotspot:
                return String(localized: "Hotspot")
            }
        }
    }

    public var id: String { "\(transport.rawValue)-\(host)-\(bsdInterface ?? "none")" }

    public let transport: Transport
    public let host: String
    public let bsdInterface: String?
    public let usbSerialNumber: String?
    public let productName: String

    public init(
        transport: Transport,
        host: String,
        bsdInterface: String?,
        usbSerialNumber: String?,
        productName: String
    ) {
        self.transport = transport
        self.host = host
        self.bsdInterface = bsdInterface
        self.usbSerialNumber = usbSerialNumber
        self.productName = productName
    }

    public var displaySummary: String {
        switch transport {
        case .usb:
            if let iface = bsdInterface {
                return String(localized: "USB Cable (\(iface))")
            }
            return String(localized: "USB Cable")
        case .wifi:
            return String(localized: "Wi-Fi (\(host))")
        case .hotspot:
            return String(localized: "Personal Hotspot (\(host))")
        }
    }
}

/// Discovers Sony Digital Paper (`_digitalpaper._tcp`) over local Wi-Fi via Bonjour (works on both iPhone and Mac).
public enum DPTBonjourDiscovery {
    public static func discoverWiFiHosts(timeout: TimeInterval = 2.0) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let helper = BonjourCollector()
                helper.start(timeout: timeout) { hosts in
                    continuation.resume(returning: hosts)
                }
            }
        }
    }

    private final class BonjourCollector: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
        private let browser = NetServiceBrowser()
        private var services: [NetService] = []
        private var discoveredHosts: [String] = []
        private var finished = false
        private var completion: (([String]) -> Void)?
        private var selfRetain: BonjourCollector?

        func start(timeout: TimeInterval, completion: @escaping ([String]) -> Void) {
            self.selfRetain = self
            self.completion = completion
            browser.delegate = self
            browser.includesPeerToPeer = true
            browser.searchForServices(ofType: "_digitalpaper._tcp.", inDomain: "local.")

            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish()
            }
        }

        private func finish() {
            guard !finished else { return }
            finished = true
            browser.stop()
            for svc in services {
                svc.stop()
            }
            services.removeAll()
            let unique = NSOrderedSet(array: discoveredHosts).array as? [String] ?? discoveredHosts
            let cb = completion
            completion = nil
            selfRetain = nil
            cb?(unique)
        }

        func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
            services.append(service)
            service.delegate = self
            service.resolve(withTimeout: 1.5)
        }

        func netServiceDidResolveAddress(_ sender: NetService) {
            // Prefer concrete IPv4 addresses first so connecting does not depend on `.local` DNS retry
            if let addrs = sender.addresses {
                for addrData in addrs {
                    addrData.withUnsafeBytes { rawPtr in
                        guard let base = rawPtr.baseAddress else { return }
                        let sa = base.assumingMemoryBound(to: sockaddr.self)
                        if Int32(sa.pointee.sa_family) == AF_INET {
                            var sin = base.assumingMemoryBound(to: sockaddr_in.self).pointee
                            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                            if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                                let ip = String(cString: buf)
                                if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                                    discoveredHosts.append(ip)
                                }
                            }
                        }
                    }
                }
            }
            if var host = sender.hostName, !host.isEmpty {
                if host.hasSuffix(".") {
                    host.removeLast()
                }
                discoveredHosts.append(host)
            }
        }
    }
}

/// Zero-overhead Personal Hotspot discovery (`bridge100` / `172.20.10.2..14`) for outdoor use without external Wi-Fi.
/// - Sends 0 network packets when Personal Hotspot is inactive (`getifaddrs` check takes < 0.1ms).
/// - Strictly binds probe sockets to the local hotspot BSD interface (`IP_BOUND_IF`) so packets never egress cellular or VPN.
/// - Probes only read-only `/api_version` & `/register/information` without exposing any pairing keys or cookies.
public enum DPTHotspotDiscovery {
    private static let maxCandidatesPerSubnet = 30
    private static let tcpConnectTimeoutMs: Int32 = 350

    private struct HotspotSubnet: Sendable {
        let bsdInterface: String
        let localIP: UInt32
        let netmask: UInt32
        let candidateIPs: [String]
    }

    /// Pure in-memory `getifaddrs()` check (< 0.1ms, 0 network packets).
    /// Returns a stable signature string when an active Personal Hotspot subnet is present, or `nil` otherwise.
    public static func activeHotspotSignature() -> String? {
        let subnets = activeHotspotSubnets()
        guard !subnets.isEmpty else { return nil }
        return subnets
            .map { "\($0.bsdInterface):\(ipv4String($0.localIP))/\(ipv4String($0.netmask))" }
            .sorted()
            .joined(separator: ",")
    }

    /// Concurrently probes active Personal Hotspot client addresses (`172.20.10.2..14` on `bridge100`)
    /// and returns verified Sony Digital Paper endpoints prioritized by `pairedSerials`.
    public static func discoverHotspotEndpoints(pairedSerials: Set<String> = []) async -> [DPTConnectionEndpoint] {
        let subnets = activeHotspotSubnets()
        guard !subnets.isEmpty else { return [] }

        var targets: [(bsdInterface: String, ip: String)] = []
        var seen = Set<String>()
        for subnet in subnets {
            for ip in subnet.candidateIPs {
                let key = "\(subnet.bsdInterface)|\(ip)"
                if seen.insert(key).inserted {
                    targets.append((subnet.bsdInterface, ip))
                }
            }
        }
        guard !targets.isEmpty else { return [] }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.allowsCellularAccess = false
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.httpCookieAcceptPolicy = .never
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfig.timeoutIntervalForRequest = 1.8
        sessionConfig.timeoutIntervalForResource = 3.0
        let probeSession = URLSession(configuration: sessionConfig)
        defer { probeSession.finishTasksAndInvalidate() }

        let matched = await withTaskGroup(of: (endpoint: DPTConnectionEndpoint, isPairedMatch: Bool)?.self) { group in
            for target in targets {
                group.addTask {
                    let tcpOpen = await Task.detached(priority: .userInitiated) {
                        isTCPPortOpenOnInterface(
                            ipv4: target.ip,
                            port: DPTClient.deviceHTTPPort,
                            bsdInterface: target.bsdInterface,
                            timeoutMs: tcpConnectTimeoutMs
                        )
                    }.value
                    guard tcpOpen else { return nil }

                    guard let regInfo = await verifySonyDigitalPaperHTTP(
                        ipv4: target.ip,
                        bsdInterface: target.bsdInterface,
                        session: probeSession
                    ) else {
                        return nil
                    }

                    let serial = regInfo.serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isPaired = serial.map { sn in
                        pairedSerials.contains(where: { saved in
                            sn == saved || sn.hasSuffix(saved) || saved.hasSuffix(sn)
                        })
                    } ?? false

                    let ep = DPTConnectionEndpoint(
                        transport: .hotspot,
                        host: target.ip,
                        bsdInterface: target.bsdInterface,
                        usbSerialNumber: serial,
                        productName: regInfo.modelName ?? "Digital Paper"
                    )
                    return (ep, isPaired)
                }
            }

            var collected: [(endpoint: DPTConnectionEndpoint, isPairedMatch: Bool)] = []
            for await item in group {
                if let item {
                    collected.append(item)
                }
            }
            return collected
        }

        return matched
            .sorted { a, b in
                if a.isPairedMatch != b.isPairedMatch {
                    return a.isPairedMatch && !b.isPairedMatch
                }
                return a.endpoint.host < b.endpoint.host
            }
            .map(\.endpoint)
    }

    // MARK: - Private Interface & Socket Helpers

    private static func activeHotspotSubnets() -> [HotspotSubnet] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [HotspotSubnet] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first

        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }

            let flags = ifa.ifa_flags
            let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
            guard (flags & requiredFlags) == requiredFlags,
                  (flags & UInt32(IFF_LOOPBACK)) == 0,
                  let addrPtr = ifa.ifa_addr,
                  let maskPtr = ifa.ifa_netmask,
                  Int32(addrPtr.pointee.sa_family) == AF_INET,
                  Int32(maskPtr.pointee.sa_family) == AF_INET else {
                continue
            }

            let name = String(cString: ifa.ifa_name)
            let sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let maskSin = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }

            let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
            let mask = UInt32(bigEndian: maskSin.sin_addr.s_addr)

            guard isRFC1918PrivateIPv4(ip),
                  mask >= 0xFFFF0000,
                  mask < 0xFFFFFFFF else {
                continue
            }

            // 1. Hotspot host bridge (`bridge100` on iPhone Personal Hotspot / macOS Internet Sharing)
            #if os(iOS)
            let isHotspotBridge = name.hasPrefix("bridge")
            #else
            let isHotspotBridge = (name == "bridge100")
            #endif

            // 2. Sibling client connected to an iPhone Personal Hotspot (`172.20.10.0/28` on `en*`)
            let isSiblingOnIOSHotspot = name.hasPrefix("en") && (ip & 0xFFFFFFF0) == 0xAC140A00 && mask == 0xFFFFFFF0

            guard isHotspotBridge || isSiblingOnIOSHotspot else {
                continue
            }

            let network = ip & mask
            let broadcast = network | ~mask
            guard broadcast > network + 1 else { continue }

            let gatewayIP = network &+ 1
            var candidates: [String] = []
            var candidateHost = network &+ 1
            while candidateHost < broadcast && candidates.count < maxCandidatesPerSubnet {
                if candidateHost != ip && !(isSiblingOnIOSHotspot && candidateHost == gatewayIP) {
                    candidates.append(ipv4String(candidateHost))
                }
                candidateHost &+= 1
            }

            if !candidates.isEmpty {
                results.append(
                    HotspotSubnet(
                        bsdInterface: name,
                        localIP: ip,
                        netmask: mask,
                        candidateIPs: candidates
                    )
                )
            }
        }

        return results
    }

    private static func isRFC1918PrivateIPv4(_ ip: UInt32) -> Bool {
        // 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if (ip & 0xFF000000) == 0x0A000000 { return true }
        if (ip & 0xFFF00000) == 0xAC100000 { return true }
        if (ip & 0xFFFF0000) == 0xC0A80000 { return true }
        return false
    }

    private static func ipv4String(_ ipHostOrder: UInt32) -> String {
        let b0 = (ipHostOrder >> 24) & 0xFF
        let b1 = (ipHostOrder >> 16) & 0xFF
        let b2 = (ipHostOrder >> 8) & 0xFF
        let b3 = ipHostOrder & 0xFF
        return "\(b0).\(b1).\(b2).\(b3)"
    }

    private static func isTCPPortOpenOnInterface(
        ipv4: String,
        port: UInt16,
        bsdInterface: String,
        timeoutMs: Int32
    ) -> Bool {
        var inAddr = in_addr()
        guard inet_pton(AF_INET, ipv4, &inAddr) == 1 else { return false }

        var ifIndex = if_nametoindex(bsdInterface)
        guard ifIndex != 0 else { return false }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size)) == 0 else {
            return false
        }

        let origFlags = fcntl(fd, F_GETFL, 0)
        guard origFlags >= 0 else { return false }
        _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = port.bigEndian
        sin.sin_addr = inAddr

        let rc = withUnsafePointer(to: &sin) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard Darwin.poll(&pfd, 1, timeoutMs) > 0 else {
            return false
        }

        var soErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen) == 0 && soErr == 0
    }

    private static func verifySonyDigitalPaperHTTP(
        ipv4: String,
        bsdInterface: String,
        session: URLSession
    ) async -> DPTRegisterInfo? {
        let fw = LocalPortForwarder(remoteHost: ipv4, remotePort: DPTClient.deviceHTTPPort, bsdInterface: bsdInterface)
        guard let localPort = try? fw.start() else { return nil }
        defer { fw.stop() }

        guard let verURL = URL(string: "http://127.0.0.1:\(localPort)/api_version") else { return nil }
        var verReq = URLRequest(url: verURL, timeoutInterval: 1.8)
        verReq.setValue("digitalpaper.local:8080", forHTTPHeaderField: "Host")

        guard let (verData, verResp) = try? await session.data(for: verReq),
              (verResp as? HTTPURLResponse)?.statusCode == 200,
              let parsedVer = try? JSONDecoder().decode(DPTApiVersionResponse.self, from: verData),
              !parsedVer.value.isEmpty else {
            return nil
        }

        if let infoURL = URL(string: "http://127.0.0.1:\(localPort)/register/information") {
            var infoReq = URLRequest(url: infoURL, timeoutInterval: 1.8)
            infoReq.setValue("digitalpaper.local:8080", forHTTPHeaderField: "Host")
            if let (infoData, infoResp) = try? await session.data(for: infoReq),
               (infoResp as? HTTPURLResponse)?.statusCode == 200,
               let parsedInfo = try? JSONDecoder().decode(DPTRegisterInfo.self, from: infoData) {
                return parsedInfo
            }
        }

        return DPTRegisterInfo(deviceColor: nil, modelName: "Digital Paper", serialNumber: nil, skuCode: nil)
    }
}

#if os(macOS)
public enum DPTUsbDiscovery {
    public static let sonyVendorID: Int = 0x054C
    public static let pidCDCACM: Int = 0x0BE5
    public static let pidEthernet: Int = 0x0BDD

    private static let cmdChangeToCDCECM: [UInt8] = [
        0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01, 0x04
    ]

    /// Detects any Sony Digital Paper currently in USB Serial (CDC-ACM) mode and sends the 10-byte switch-to-CDC-ECM command.
    /// Returns true if at least one serial device was switched (caller should wait ~2s for CDC-ECM interface to appear).
    @discardableResult
    public static func switchSerialDevicesToEthernetIfNeeded() -> Bool {
        let calloutPaths = findSonySerialCalloutPaths()
        guard !calloutPaths.isEmpty else { return false }

        var switchedAny = false
        for path in calloutPaths {
            if sendSwitchToEthernetCommand(bsdCalloutPath: path) {
                switchedAny = true
            }
        }
        return switchedAny
    }

    /// Discovers connected USB CDC-ECM Sony Digital Paper endpoints.
    public static func discoverUSBEndpoints() -> [DPTConnectionEndpoint] {
        let rawDevices = findSonyUSBDevices(productID: pidEthernet)
        var endpoints: [DPTConnectionEndpoint] = []

        for dev in rawDevices {
            guard let bsdName = dev.bsdName, !bsdName.isEmpty else { continue }
            guard interfaceHasLinkLocalIPv6(bsdName: bsdName) else { continue }

            var candidateHosts: [String] = []
            if let serial = dev.serialNumber,
               let computed = computeIPv6FromSerial(serial) {
                candidateHosts.append(computed)
            }

            for host in candidateHosts {
                endpoints.append(
                    DPTConnectionEndpoint(
                        transport: .usb,
                        host: host,
                        bsdInterface: bsdName,
                        usbSerialNumber: dev.serialNumber,
                        productName: dev.productName ?? "DPT-RP1"
                    )
                )
            }
        }

        return endpoints
    }

    /// Sends a quick multicast ping on the USB Ethernet interface to warm up macOS NDP neighbor table,
    /// and returns any discovered peer link-local IPv6 addresses on that interface.
    public static func warmUpNDPAndListPeerIPv6(bsdInterface: String) -> [String] {
        let localAddrs = Set(localLinkLocalIPv6Addresses(bsdName: bsdInterface).map { normalizeIPv6($0) })

        let pingProc = Process()
        pingProc.executableURL = URL(fileURLWithPath: "/sbin/ping6")
        pingProc.arguments = ["-c", "1", "-I", bsdInterface, "ff02::1"]
        pingProc.standardOutput = Pipe()
        pingProc.standardError = Pipe()
        try? pingProc.run()

        // Wait up to 600ms for ping6
        let deadline = Date().addingTimeInterval(0.6)
        while pingProc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if pingProc.isRunning {
            pingProc.terminate()
        }

        // Read `ndp -an` to collect any peer link-local addresses on bsdInterface
        let ndpProc = Process()
        ndpProc.executableURL = URL(fileURLWithPath: "/usr/sbin/ndp")
        ndpProc.arguments = ["-an"]
        let pipe = Pipe()
        ndpProc.standardOutput = pipe
        ndpProc.standardError = Pipe()
        var peers: [String] = []

        if (try? ndpProc.run()) != nil {
            ndpProc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            let suffix = "%\(bsdInterface)"
            for line in output.components(separatedBy: .newlines) {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                guard let first = parts.first else { continue }
                let addrToken = String(first)
                guard addrToken.hasSuffix(suffix), addrToken.hasPrefix("fe80:") else { continue }
                let rawIP = String(addrToken.dropLast(suffix.count))
                let norm = normalizeIPv6(rawIP)
                if !localAddrs.contains(norm) {
                    peers.append(norm)
                }
            }
        }

        return peers
    }

    /// Computes Sony Digital Paper's deterministic USB Ethernet IPv6 link-local address from its 15-digit USB serial number
    /// using the Linux `hash_64` + EUI-64 derivation from `mw-discovery-ctrl/lib/util.js`.
    public static func computeIPv6FromSerial(_ serialNumber: String) -> String? {
        let trimmed = serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let serialVal = UInt64(trimmed) else { return nil }

        var hash = serialVal
        var n = hash

        n = n << 18
        hash = hash &- n
        n = n << 33
        hash = hash &- n
        n = n << 3
        hash = hash &+ n
        n = n << 3
        hash = hash &- n
        n = n << 4
        hash = hash &+ n
        n = n << 2
        hash = n &+ hash

        let mac48 = hash >> 16
        let b0 = UInt8((mac48 >> 40) & 0xFC)
        let b1 = UInt8((mac48 >> 32) & 0xFF)
        let b2 = UInt8((mac48 >> 24) & 0xFF)
        let b3 = UInt8((mac48 >> 16) & 0xFF)
        let b4 = UInt8((mac48 >> 8) & 0xFF)
        let b5 = UInt8(mac48 & 0xFF)

        let full = String(
            format: "fe80:0000:0000:0000:%02x%02x:%02xff:fe%02x:%02x%02x",
            b0, b1, b2, b3, b4, b5
        )
        return normalizeIPv6(full)
    }

    public static func normalizeIPv6(_ ip: String) -> String {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, ip, &addr) == 1 else { return ip }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else { return ip }
        return String(cString: buf)
    }

    // MARK: - Private IOKit & Interface Helpers

    private struct RawUSBInfo {
        let serialNumber: String?
        let productName: String?
        let bsdName: String?
        let calloutDevice: String?
    }

    private static func findSonySerialCalloutPaths() -> [String] {
        findSonyUSBDevices(productID: pidCDCACM).compactMap { $0.calloutDevice }
    }

    private static func findSonyUSBDevices(productID: Int) -> [RawUSBInfo] {
        var results: [RawUSBInfo] = []
        var seenPaths = Set<String>()

        for className in ["IOUSBHostDevice", kIOUSBDeviceClassName] {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }

                guard let vid = intProperty(service, key: "idVendor"),
                      let pid = intProperty(service, key: "idProduct"),
                      vid == sonyVendorID,
                      pid == productID else {
                    continue
                }

                var pathBuf = [CChar](repeating: 0, count: 512)
                IORegistryEntryGetPath(service, kIOServicePlane, &pathBuf)
                let regPath = String(cString: pathBuf)
                if !regPath.isEmpty {
                    if seenPaths.contains(regPath) { continue }
                    seenPaths.insert(regPath)
                }

                let serial = stringProperty(service, key: "kUSBSerialNumberString")
                    ?? stringProperty(service, key: "USB Serial Number")
                let product = stringProperty(service, key: "kUSBProductString")
                    ?? stringProperty(service, key: "USB Product Name")
                let bsdName = recursiveStringProperty(service, key: kIOBSDNameKey)
                let callout = recursiveStringProperty(service, key: "IOCalloutDevice")

                results.append(
                    RawUSBInfo(
                        serialNumber: serial,
                        productName: product,
                        bsdName: bsdName,
                        calloutDevice: callout
                    )
                )
            }
        }

        return results
    }

    private static func intProperty(_ entry: io_registry_entry_t, key: String) -> Int? {
        guard let ref = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (ref as? NSNumber)?.intValue
    }

    private static func stringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let ref = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return ref as? String
    }

    private static func recursiveStringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let ref = IORegistryEntrySearchCFProperty(
            entry,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        ) else {
            return nil
        }
        return ref as? String
    }

    private static func sendSwitchToEthernetCommand(bsdCalloutPath: String) -> Bool {
        let fd = Darwin.open(bsdCalloutPath, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }

        var tty = termios()
        if tcgetattr(fd, &tty) == 0 {
            cfmakeraw(&tty)
            cfsetspeed(&tty, speed_t(B9600))
            tty.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            tty.c_cflag &= ~tcflag_t(PARENB | CSTOPB)
            _ = tcsetattr(fd, TCSANOW, &tty)
        }

        let written = cmdChangeToCDCECM.withUnsafeBytes { rawPtr -> Int in
            guard let base = rawPtr.baseAddress else { return -1 }
            return Darwin.write(fd, base, cmdChangeToCDCECM.count)
        }
        _ = tcdrain(fd)
        return written == cmdChangeToCDCECM.count
    }

    private static func interfaceHasLinkLocalIPv6(bsdName: String) -> Bool {
        !localLinkLocalIPv6Addresses(bsdName: bsdName).isEmpty
    }

    private static func localLinkLocalIPv6Addresses(bsdName: String) -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var addrs: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor?.pointee {
            let name = String(cString: ifa.ifa_name)
            if name == bsdName,
               let sa = ifa.ifa_addr,
               Int32(sa.pointee.sa_family) == AF_INET6 {
                var sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if inet_ntop(AF_INET6, &sin6.sin6_addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if ip.lowercased().hasPrefix("fe80:") {
                        addrs.append(ip)
                    }
                }
            }
            cursor = ifa.ifa_next
        }
        return addrs
    }
}
#endif
