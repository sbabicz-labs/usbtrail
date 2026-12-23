import Foundation

// See LINKTYPE_USB_DARWIN. The operation ID occupies bytes 16...23 on macOS.
struct Transfers {
    private struct Request: Hashable {
        let id: UInt64
        let location: UInt32
        let address: UInt8
    }

    private var descriptors: [Request: UInt8] = [:]
    private struct Activity {
        let source: String
        let pipe: String
        let port: Int?
        let transfer: Event.Transfer
    }
    private var activity: [String: Activity] = [:]
    var summarize = false

    mutating func flush() -> [Event] {
        defer { activity.removeAll(keepingCapacity: true) }
        return activity.keys.sorted().compactMap { key in
            guard let row = activity[key] else { return nil }
            let noun = row.transfer.count == 1 ? "transfer" : "transfers"
            let detail = "\(row.pipe) · \(row.transfer.count) \(noun) · \(row.transfer.bytes) B"
            var event = Event(.activity, row.source, detail, port: row.port)
            event.transfer = row.transfer
            return event
        }
    }

    mutating func decode(_ bytes: [UInt8], on state: Snapshot) throws -> [Event] {
        guard bytes.count >= 32, bytes[1] == 1, bytes[3] <= 1, bytes[29] < 128,
              bytes[30] & 0x70 == 0, bytes[31] <= 3 else { throw Failure("Invalid Darwin USB header") }
        let header = Int(bytes[2])
        guard header >= 32, header <= bytes.count else { throw Failure("Invalid Darwin USB header length") }
        let submit = bytes[3] == 0
        let amount = bytes.little32(4)
        let status = bytes.little32(8)
        let location = bytes.little32(24)
        let endpoint = bytes[30] & 15
        let direction = bytes[30] & 0x80 == 0 ? "OUT" : "IN"
        let transfer = ["CTRL", "ISO", "BULK", "INTR"][Int(bytes[31])]
        let source = state.source(location, Int(bytes[29]))
        let port = state.rootPorts[location & 0xfff00000]
        let failed = !submit && status != 0
        let pipe = "\(transfer) \(direction) ep\(endpoint)"
        var metadata = Event.Transfer(bus: location >> 24, address: bytes[29], endpoint: endpoint, type: transfer,
                                      direction: direction, bytes: UInt64(amount), status: status)
        if summarize, bytes[31] != 0, !failed {
            if !submit {
                let key = "\(location) \(source) \(pipe)"
                if let prior = activity[key] {
                    metadata.count += prior.transfer.count
                    metadata.bytes += prior.transfer.bytes
                }
                activity[key] = Activity(source: source, pipe: pipe, port: port, transfer: metadata)
            }
            return []
        }
        var detail = "\(pipe) · \(amount) B"
        var flags = [Event]()
        if failed { detail += String(format: " · status 0x%08x", status) }

        if bytes[31] == 0 && endpoint == 0 {
            let roles = try control(bytes, header: header, detail: &detail)
            flags = reviews(roles, at: source, port: port)
        }
        let kind: Event.Kind = failed ? .error : (submit ? .request : .complete)
        var event = Event(kind, source, detail, port: port)
        event.transfer = metadata
        return [event] + flags
    }

    private mutating func control(_ bytes: [UInt8], header: Int, detail: inout String) throws -> Set<Function> {
        let amount = bytes.little32(4)
        let id = UInt64(bytes.little32(16)) | UInt64(bytes.little32(20)) << 32
        let key = Request(id: id, location: bytes.little32(24), address: bytes[29])
        let requested = descriptors.removeValue(forKey: key)
        if bytes[3] == 0 {
            guard bytes.count - header >= 8 else { throw Failure("Truncated USB setup packet") }
            let setup = Array(bytes[header..<(header + 8)])
            detail += " · " + describeSetup(setup)
            if setup[0] == 0x80, setup[1] == 6, [1, 2].contains(setup[3]) {
                // Bound state even when a capture omits every completion.
                if descriptors.count >= 256 { descriptors.removeAll(keepingCapacity: true) }
                descriptors[key] = setup[3]
            }
        } else if bytes.little32(8) == 0, let requested, bytes.count - header >= 2,
                  amount >= 2, bytes[header + 1] == requested {
            let body = Array(bytes.dropFirst(header).prefix(Int(amount)))
            if requested == 1, body.count >= 18, body[0] == 18 {
                detail += String(format: " · Device %04x:%04x", body.little16(8), body.little16(10))
            } else if requested == 2, body.count >= 9, body[0] == 9 {
                let roles = configuration(body)
                if !roles.isEmpty {
                    let names = Function.allCases.filter(roles.contains).map(\.rawValue)
                    detail += " · " + names.joined(separator: " + ")
                    return roles
                }
            }
        }
        return []
    }
}

private let standardRequests: [UInt8: String] = [
    0: "GET_STATUS", 1: "CLEAR_FEATURE", 3: "SET_FEATURE", 8: "GET_CONFIGURATION", 10: "GET_INTERFACE"
]

private func describeSetup(_ setup: [UInt8]) -> String {
    let type = (setup[0] >> 5) & 3
    if type != 0 {
        let label = ["Standard", "Class", "Vendor", "Reserved"][Int(type)]
        return String(format: "%@ request 0x%02x", label, setup[1])
    }
    if let name = standardRequests[setup[1]] { return name }
    let value = setup.little16(2)
    switch setup[1] {
    case 5: return "SET_ADDRESS \(value)"
    case 6:
        let names: [UInt8: String] = [1: "Device", 2: "Configuration", 3: "String", 4: "Interface",
                                     5: "Endpoint", 6: "Qualifier", 15: "BOS", 0x22: "Report"]
        return "GET_DESCRIPTOR " + (names[setup[3]] ?? String(format: "0x%02x", setup[3]))
    case 9: return "SET_CONFIGURATION \(value)"
    case 11: return "SET_INTERFACE \(setup.little16(4)) alt \(value)"
    default: return String(format: "Standard request 0x%02x", setup[1])
    }
}

private func configuration(_ bytes: [UInt8]) -> Set<Function> {
    var roles = Set<Function>()
    var cursor = 9
    let end = min(bytes.count, Int(bytes.little16(2)))
    while cursor + 2 <= end {
        let length = Int(bytes[cursor])
        guard length >= 2, cursor + length <= end else { break }
        if bytes[cursor + 1] == 4, length >= 9 {
            roles.insert(Function(Int(bytes[cursor + 5]), Int(bytes[cursor + 6]), Int(bytes[cursor + 7])))
        }
        cursor += length
    }
    return roles
}

private extension Array where Element == UInt8 {
    func little16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func little32(_ offset: Int) -> UInt32 {
        UInt32(little16(offset)) | UInt32(little16(offset + 2)) << 16
    }
}
