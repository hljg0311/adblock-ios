import Foundation

struct DNSQuery {
    let id: UInt16
    let domain: String
    let qtype: UInt16
    let questionEnd: Int
    let raw: Data
}

enum DNSMessage {
    static func parseQuery(_ data: Data) -> DNSQuery? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)
        let id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let qdcount = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        guard qdcount >= 1 else { return nil }
        var offset = 12
        var labels: [String] = []
        while offset < bytes.count {
            let len = Int(bytes[offset])
            if len == 0 {
                offset += 1
                break
            }
            if len & 0xC0 == 0xC0 { return nil }
            offset += 1
            guard offset + len <= bytes.count else { return nil }
            let label = String(bytes: bytes[offset..<offset + len], encoding: .utf8) ?? ""
            labels.append(label)
            offset += len
        }
        guard offset + 4 <= bytes.count else { return nil }
        let qtype = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        let domain = labels.joined(separator: ".").lowercased()
        return DNSQuery(id: id, domain: domain, qtype: qtype, questionEnd: offset + 4, raw: data)
    }

    static func blockedResponse(for query: DNSQuery) -> Data {
        var resp = Data()
        resp.append(UInt8(query.id >> 8))
        resp.append(UInt8(query.id & 0xFF))
        let isAddressQuery = (query.qtype == 1 || query.qtype == 28)
        let flags: UInt16 = isAddressQuery ? 0x8180 : 0x8183
        resp.append(UInt8(flags >> 8))
        resp.append(UInt8(flags & 0xFF))
        resp.append(contentsOf: [0, 1])
        resp.append(contentsOf: [0, isAddressQuery ? 1 : 0])
        resp.append(contentsOf: [0, 0, 0, 0])
        let rawBytes = [UInt8](query.raw)
        resp.append(contentsOf: rawBytes[12..<query.questionEnd])
        if isAddressQuery {
            resp.append(contentsOf: [0xC0, 0x0C])
            resp.append(UInt8(query.qtype >> 8))
            resp.append(UInt8(query.qtype & 0xFF))
            resp.append(contentsOf: [0, 1])
            resp.append(contentsOf: [0, 0, 0, 60])
            if query.qtype == 1 {
                resp.append(contentsOf: [0, 4, 0, 0, 0, 0])
            } else {
                resp.append(contentsOf: [0, 16])
                resp.append(contentsOf: [UInt8](repeating: 0, count: 16))
            }
        }
        return resp
    }
}
