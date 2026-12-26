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
                return String(localized: "USB 数据线直连 (\(iface))")
            }
            return String(localized: "USB 数据线直连")
        case .wifi:
            return String(localized: "Wi-Fi 无线 (\(host))")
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
