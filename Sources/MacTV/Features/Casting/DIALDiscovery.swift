import Darwin
import Foundation
import Network

/// Parsed SSDP datagram received on UDP 239.255.255.250:1900.
struct SSDPRequest: Equatable, Sendable {
    let method: String
    let path: String
    let headers: [String: String]

    var searchTarget: String? { headers["st"] }

    static func parse(_ data: Data) -> SSDPRequest? {
        guard data.count <= 8192, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard let head = lines.first else { return nil }
        let parts = head.split(separator: " ")
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, headers[key] == nil {
                headers[key] = value
            }
        }
        return SSDPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers)
    }

    /// True when the sender is looking for a DIAL receiver.
    var matchesDIAL: Bool {
        guard method == "M-SEARCH", path == "*", let target = searchTarget?.lowercased() else { return false }
        return target == DIALDiscovery.serviceType
            || target == DIALDiscovery.deviceType
            || target == "ssdp:all"
            || target == "upnp:rootdevice"
    }
}

/// One active non-loopback IPv4 LAN interface that can join SSDP multicast.
struct LANInterface: Equatable, Sendable {
    let name: String
    let address: String
    let addressValue: UInt32
    let netmaskValue: UInt32

    func contains(peerIPv4: UInt32) -> Bool {
        netmaskValue != 0 && (peerIPv4 & netmaskValue) == (addressValue & netmaskValue)
    }
}

/// Caps SSDP replies so a flood of M-SEARCH packets (or spoofed ones, to bounce replies at a
/// victim) can't keep the main thread busy or turn Mac TV into an amplifier. A phone searching
/// sends a few packets a second; that's well inside both limits.
struct SSDPReplyLimiter {
    var perPeerPerSecond = 4
    var totalPerSecond = 30
    private var recent: [TimeInterval] = []
    private var recentByPeer: [UInt32: [TimeInterval]] = [:]

    init(perPeerPerSecond: Int = 4, totalPerSecond: Int = 30) {
        self.perPeerPerSecond = perPeerPerSecond
        self.totalPerSecond = totalPerSecond
    }

    mutating func allow(peer: UInt32, now: TimeInterval) -> Bool {
        let since = now - 1
        recent.removeAll { $0 <= since }
        if recentByPeer.count > 256 { recentByPeer = recentByPeer.filter { $0.value.contains { $0 > since } } }
        var peerRecent = recentByPeer[peer, default: []].filter { $0 > since }
        guard recent.count < totalPerSecond, peerRecent.count < perPeerPerSecond else {
            recentByPeer[peer] = peerRecent
            return false
        }
        recent.append(now)
        peerRecent.append(now)
        recentByPeer[peer] = peerRecent
        return true
    }
}

/// Responds to SSDP `M-SEARCH` multicast packets on UDP 239.255.255.250:1900 so YouTube apps on
/// phones discover Mac TV on the local network.
@MainActor
final class DIALDiscovery {
    nonisolated static let multicastAddress = "239.255.255.250"
    nonisolated static let multicastPort: UInt16 = 1900
    nonisolated static let serviceType = "urn:dial-multiscreen-org:service:dial:1"
    nonisolated static let deviceType = "urn:dial-multiscreen-org:device:dial:1"

    private let deviceUUID: () -> String
    private let httpPort: () -> UInt16?
    nonisolated(unsafe) private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var pathMonitor: NWPathMonitor?
    private var joinedAddresses: Set<String> = []
    /// Refreshed when the network changes, not on every packet.
    private var interfaces: [LANInterface] = []
    private var limiter = SSDPReplyLimiter()
    private(set) var isRunning = false

    init(deviceUUID: @escaping () -> String, httpPort: @escaping () -> UInt16?) {
        self.deviceUUID = deviceUUID
        self.httpPort = httpPort
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    /// Starts listening for SSDP multicast discovery packets on the local network.
    func start() {
        guard !isRunning else { return }
        let sock = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else {
            Log.cast.error("Could not create DIAL SSDP socket: \(errno, privacy: .public)")
            return
        }

        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(sock, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK) }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = Self.multicastPort.bigEndian
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound = withUnsafePointer(to: &bindAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard bound else {
            Log.cast.error("Could not bind DIAL SSDP port 1900: \(errno, privacy: .public)")
            Darwin.close(sock)
            return
        }

        fd = sock
        isRunning = true
        joinMulticastGroups()

        let source = DispatchSource.makeReadSource(fileDescriptor: sock, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drainSocket() }
        }
        source.setCancelHandler {
            Darwin.close(sock)
        }
        source.resume()
        readSource = source

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { self?.joinMulticastGroups() }
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        Log.cast.notice("DIAL SSDP discovery started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        pathMonitor?.cancel()
        pathMonitor = nil
        joinedAddresses.removeAll()
        if let source = readSource {
            readSource = nil
            fd = -1
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    func refreshInterfaces() {
        guard isRunning else { return }
        joinMulticastGroups()
    }

    private func joinMulticastGroups() {
        guard fd >= 0 else { return }
        let interfaces = Self.lanInterfaces()
        self.interfaces = interfaces
        let active = Set(interfaces.map(\.address))
        joinedAddresses = joinedAddresses.intersection(active)

        var group = in_addr()
        guard inet_pton(AF_INET, Self.multicastAddress, &group) == 1 else { return }

        for iface in interfaces where !joinedAddresses.contains(iface.address) {
            var mreq = ip_mreq(imr_multiaddr: group, imr_interface: in_addr(s_addr: iface.addressValue.bigEndian))
            let result = setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))
            if result == 0 || errno == EADDRINUSE {
                joinedAddresses.insert(iface.address)
            }
        }
    }

    private func drainSocket() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        // At most 64 packets per wake-up; the read source fires again for anything left.
        for _ in 0..<64 {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                }
            }
            if count <= 0 { break }
            let peerIP = UInt32(bigEndian: sender.sin_addr.s_addr)
            // Only phones on one of this Mac's own subnets: multicast search never comes from further away.
            guard Self.isPrivateIPv4(peerIP), interfaces.contains(where: { $0.contains(peerIPv4: peerIP) }) else { continue }
            guard let request = SSDPRequest.parse(Data(buffer.prefix(count))), request.matchesDIAL else { continue }
            guard let port = httpPort(),
                  limiter.allow(peer: peerIP, now: ProcessInfo.processInfo.systemUptime) else { continue }
            guard let localIP = Self.responseAddress(forPeerIPv4: peerIP, interfaces: interfaces) else { continue }
            let reply = Self.response(location: "http://\(localIP):\(port)/dd.xml", uuid: deviceUUID())
            reply.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                _ = withUnsafePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.sendto(fd, base, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    /// Formats the SSDP unicast response for a DIAL `M-SEARCH`.
    static func response(location: String, uuid: String, date: Date = Date(),
                         appVersion: String = Updater.currentVersion) -> Data {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osToken = "macOS/\(os.majorVersion).\(os.minorVersion)"
        let headers = [
            "HTTP/1.1 200 OK",
            "CACHE-CONTROL: max-age=1800",
            "DATE: \(httpDate(date))",
            "EXT:",
            "LOCATION: \(location)",
            "SERVER: \(osToken) UPnP/1.0 MacTV/\(appVersion)",
            "ST: \(serviceType)",
            "USN: uuid:\(uuid)::\(serviceType)",
            "",
            "",
        ]
        return Data(headers.joined(separator: "\r\n").utf8)
    }

    static func responseAddress(forPeerIPv4 peerIP: UInt32, interfaces: [LANInterface]) -> String? {
        if let sameSubnet = interfaces.first(where: { $0.contains(peerIPv4: peerIP) }) {
            return sameSubnet.address
        }
        return (interfaces.first { $0.name == "en0" } ?? interfaces.first { $0.name.hasPrefix("en") } ?? interfaces.first)?.address
    }

    static func isPrivateIPv4(_ value: UInt32) -> Bool {
        let a = (value >> 24) & 0xFF
        let b = (value >> 16) & 0xFF
        return a == 127 || a == 10
            || (a == 172 && (16...31).contains(b))
            || (a == 192 && b == 168)
            || (a == 169 && b == 254)
            || (a == 100 && (64...127).contains(b))
    }

    /// Active non-loopback IPv4 LAN interfaces eligible for multicast SSDP.
    static func lanInterfaces() -> [LANInterface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var found: [LANInterface] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let addr = entry.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0,
                  flags & IFF_LOOPBACK == 0,
                  flags & IFF_MULTICAST != 0 else { continue }
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ipVal = UInt32(bigEndian: sin.sin_addr.s_addr)
            let a = (ipVal >> 24) & 0xFF
            let b = (ipVal >> 16) & 0xFF
            // Skip link-local and Tailscale CGNAT addresses for LAN multicast.
            if (a == 169 && b == 254) || (a == 100 && (64...127).contains(b)) { continue }

            var maskVal: UInt32 = 0
            if let mask = entry.pointee.ifa_netmask, mask.pointee.sa_family == UInt8(AF_INET) {
                let maskSin = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                maskVal = UInt32(bigEndian: maskSin.sin_addr.s_addr)
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            found.append(LANInterface(name: name, address: String(cBuffer: host), addressValue: ipVal, netmaskValue: maskVal))
        }
        return found
    }

    /// Made once: a DateFormatter is costly to create, and formatting with one is thread-safe.
    nonisolated(unsafe) private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter
    }()

    private static func httpDate(_ date: Date) -> String {
        httpDateFormatter.string(from: date)
    }
}
