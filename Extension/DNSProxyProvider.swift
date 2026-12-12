import Foundation
import Network
import NetworkExtension

class DNSProxyProvider: NEDNSProxyProvider {
    private let blocklist = Blocklist()
    private let upstream = NWEndpoint.hostPort(host: "223.5.5.5", port: 53)
    private let lock = NSLock()
    private var pendingBlocked = 0

    override func startProxy(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        blocklist.load()
        completionHandler(nil)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        flushStats()
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEDNSProxyFlow) -> Bool {
        if let udpFlow = flow as? NEDNSProxyUDPFlow {
            udpFlow.open(withLocalEndpoint: nil) { [weak self] error in
                guard error == nil, let self else { return }
                self.readUDP(udpFlow)
            }
            return true
        }
        if let tcpFlow = flow as? NEDNSProxyTCPFlow {
            tcpFlow.open(withLocalEndpoint: nil) { [weak self] error in
                guard error == nil, let self else { return }
                self.readTCP(tcpFlow, buffer: Data())
            }
            return true
        }
        return false
    }

    private func readUDP(_ flow: NEDNSProxyUDPFlow) {
        flow.readDatagrams { [weak self] datagrams, endpoints, error in
            guard let self, error == nil, let datagrams, let endpoints else { return }
            for (data, endpoint) in zip(datagrams, endpoints) {
                self.process(data) { response in
                    if let response {
                        flow.writeDatagrams([response], sentBy: [endpoint]) { _ in }
                    }
                }
            }
            self.readUDP(flow)
        }
    }

    private func readTCP(_ flow: NEDNSProxyTCPFlow, buffer: Data) {
        flow.readData { [weak self] data, error in
            guard let self, error == nil, let data, !data.isEmpty else { return }
            var buf = buffer + data
            while buf.count >= 2 {
                let bytes = [UInt8](buf)
                let length = Int(bytes[0]) << 8 | Int(bytes[1])
                guard buf.count >= 2 + length else { break }
                let message = Data(bytes[2..<(2 + length)])
                buf = Data(bytes.dropFirst(2 + length))
                self.process(message) { response in
                    if let response {
                        var out = Data([UInt8(response.count >> 8), UInt8(response.count & 0xFF)])
                        out.append(response)
                        flow.writeData(out) { _ in }
                    }
                }
            }
            self.readTCP(flow, buffer: buf)
        }
    }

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
