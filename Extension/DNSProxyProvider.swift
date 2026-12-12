import Foundation
import Network
import NetworkExtension

// Packet-tunnel based DNS filter. Only DNS traffic is routed into the
// tunnel: the system is told to use 198.18.0.1 / fd00:1::1 as DNS servers
// and only those two addresses are routed here. Everything else bypasses.
class PacketTunnelProvider: NEPacketTunnelProvider {
    private let blocklist = Blocklist()
    private let upstream = NWEndpoint.hostPort(host: "223.5.5.5", port: 53)
    private let lock = NSLock()
    private var pendingBlocked = 0

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        blocklist.load()
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "198.18.0.1")

        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: "198.18.0.1", subnetMask: "255.255.255.255")]
        settings.ipv4Settings = ipv4

        let ipv6 = NEIPv6Settings(addresses: ["fd00:1::2"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [NEIPv6Route(destinationAddress: "fd00:1::1", networkPrefixLength: 128)]
        settings.ipv6Settings = ipv6

        let dns = NEDNSSettings(servers: ["198.18.0.1", "fd00:1::1"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = 1500

        setTunnelNetworkSettings(settings) { [weak self] error in
            if error == nil {
                self?.readPackets()
            }
            completionHandler(error)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        flushStats()
        completionHandler()
    }

    private func readPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            for (packet, proto) in zip(packets, protocols) {
                self.handle(packet: packet, family: proto.int32Value)
            }
            self.readPackets()
        }
    }

    private func handle(packet: Data, family: Int32) {
        let bytes = [UInt8](packet)
        guard !bytes.isEmpty else { return }
        let version = bytes[0] >> 4
        if version == 4 {
            handleIPv4(bytes)
        } else if version == 6 {
            handleIPv6(bytes)
        }
    }

    // MARK: - IPv4

    private func handleIPv4(_ bytes: [UInt8]) {
        guard bytes.count >= 28 else { return }
        let ihl = Int(bytes[0] & 0x0F) * 4
        guard ihl >= 20, bytes.count >= ihl + 8, bytes[9] == 17 else { return }
        let srcIP = Array(bytes[12..<16])
        let dstIP = Array(bytes[16..<20])
        let srcPort = UInt16(bytes[ihl]) << 8 | UInt16(bytes[ihl + 1])
        let dstPort = UInt16(bytes[ihl + 2]) << 8 | UInt16(bytes[ihl + 3])
        guard dstPort == 53 else { return }
        let payload = Data(bytes[(ihl + 8)...])
        process(payload) { [weak self] response in
            guard let self, let response else { return }
            let packet = Self.ipv4Packet(srcIP: dstIP, dstIP: srcIP, srcPort: 53, dstPort: srcPort, payload: response)
            self.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: 2)]) // AF_INET
        }
    }

    private static func ipv4Packet(srcIP: [UInt8], dstIP: [UInt8], srcPort: UInt16, dstPort: UInt16, payload: Data) -> Data {
        var packet = Data()
        let totalLength = 20 + 8 + payload.count
        packet.append(0x45)
        packet.append(0)
        packet.append(UInt8(totalLength >> 8))
        packet.append(UInt8(totalLength & 0xFF))
        packet.append(contentsOf: [0, 0, 0x40, 0]) // id, DF flag
        packet.append(64) // TTL
        packet.append(17) // UDP
        packet.append(contentsOf: [0, 0]) // checksum placeholder
        packet.append(contentsOf: srcIP)
        packet.append(contentsOf: dstIP)
        let header = [UInt8](packet)
        let checksum = internetChecksum(header)
        packet[10] = UInt8(checksum >> 8)
        packet[11] = UInt8(checksum & 0xFF)
        packet.append(UInt8(srcPort >> 8))
        packet.append(UInt8(srcPort & 0xFF))
        packet.append(UInt8(dstPort >> 8))
        packet.append(UInt8(dstPort & 0xFF))
        let udpLength = 8 + payload.count
        packet.append(UInt8(udpLength >> 8))
        packet.append(UInt8(udpLength & 0xFF))
        packet.append(contentsOf: [0, 0]) // UDP checksum 0 is legal for IPv4
        packet.append(payload)
        return packet
    }

    // MARK: - IPv6

    private func handleIPv6(_ bytes: [UInt8]) {
        guard bytes.count >= 48, bytes[6] == 17 else { return }
        let srcIP = Array(bytes[8..<24])
        let dstIP = Array(bytes[24..<40])
        let srcPort = UInt16(bytes[40]) << 8 | UInt16(bytes[41])
        let dstPort = UInt16(bytes[42]) << 8 | UInt16(bytes[43])
        guard dstPort == 53 else { return }
        let payload = Data(bytes[48...])
        process(payload) { [weak self] response in
            guard let self, let response else { return }
            let packet = Self.ipv6Packet(srcIP: dstIP, dstIP: srcIP, srcPort: 53, dstPort: srcPort, payload: response)
            self.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: 30)]) // AF_INET6
        }
    }

    private static func ipv6Packet(srcIP: [UInt8], dstIP: [UInt8], srcPort: UInt16, dstPort: UInt16, payload: Data) -> Data {
        var packet = Data()
        packet.append(contentsOf: [0x60, 0, 0, 0]) // version, traffic class, flow label
        let payloadLength = 8 + payload.count
        packet.append(UInt8(payloadLength >> 8))
        packet.append(UInt8(payloadLength & 0xFF))
        packet.append(17) // next header: UDP
        packet.append(64) // hop limit
        packet.append(contentsOf: srcIP)
        packet.append(contentsOf: dstIP)

        var udp = Data()
        udp.append(UInt8(srcPort >> 8))
        udp.append(UInt8(srcPort & 0xFF))
        udp.append(UInt8(dstPort >> 8))
        udp.append(UInt8(dstPort & 0xFF))
        udp.append(UInt8(payloadLength >> 8))
        udp.append(UInt8(payloadLength & 0xFF))
        udp.append(contentsOf: [0, 0]) // checksum placeholder
        udp.append(payload)

        // UDP checksum over pseudo-header + UDP segment (mandatory for IPv6)
        var pseudo = Data()
        pseudo.append(contentsOf: srcIP)
        pseudo.append(contentsOf: dstIP)
        pseudo.append(contentsOf: [0, 0, UInt8(payloadLength >> 8), UInt8(payloadLength & 0xFF)])
        pseudo.append(contentsOf: [0, 0, 0, 17])
        pseudo.append(udp)
        var checksum = internetChecksum([UInt8](pseudo))
        if checksum == 0 { checksum = 0xFFFF }
        udp[6] = UInt8(checksum >> 8)
        udp[7] = UInt8(checksum & 0xFF)

        packet.append(udp)
        return packet
    }

    private static func internetChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count {
            sum += UInt32(bytes[i]) << 8
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return UInt16(~sum & 0xFFFF)
    }

    // MARK: - DNS processing

    private func process(_ data: Data, completion: @escaping (Data?) -> Void) {
        guard let query = DNSMessage.parseQuery(data) else {
            forward(data, completion: completion)
            return
        }
        if blocklist.isBlocked(query.domain) {
            noteBlocked()
            completion(DNSMessage.blockedResponse(for: query))
        } else {
            forward(data, completion: completion)
        }
    }

    private func forward(_ data: Data, completion: @escaping (Data?) -> Void) {
        let connection = NWConnection(to: upstream, using: .udp)
        let once = OnceFlag()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: data, completion: .contentProcessed { _ in
                    connection.receiveMessage { responseData, _, _, _ in
                        if once.claim() {
                            completion(responseData)
                        }
                        connection.cancel()
                    }
                })
            case .failed, .cancelled:
                if once.claim() {
                    completion(nil)
                }
            default:
                break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            connection.cancel()
        }
    }

    private func noteBlocked() {
        lock.lock()
        pendingBlocked += 1
        let shouldFlush = pendingBlocked >= 5
        lock.unlock()
        if shouldFlush {
            flushStats()
        }
    }

    private func flushStats() {
        lock.lock()
        let count = pendingBlocked
        pendingBlocked = 0
        lock.unlock()
        if count > 0 {
            SharedStats.addBlocked(count)
        }
    }
}

final class OnceFlag {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
