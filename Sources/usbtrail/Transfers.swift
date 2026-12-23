import Foundation

// See LINKTYPE_USB_DARWIN. The operation ID occupies bytes 16...23 on macOS.
struct Transfers {
    private struct Request: Hashable {
        let id: UInt64
        let location: UInt32
        let address: UInt8
    }

    private var descriptors: [Request: UInt8] = [:]
    private var activity: [String: (source: String, pipe: String, count: Int, bytes: UInt64)] = [:]
    var summarize = false

    mutating func flush() -> [Event] {
        defer { activity.removeAll(keepingCapacity: true) }
        return activity.keys.sorted().compactMap { key in
            guard let row = activity[key] else { return nil }
            let noun = row.count == 1 ? "transfer" : "transfers"
            return Event(.activity, row.source, "\(row.pipe) · \(row.count) \(noun) · \(row.bytes) B")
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
        let failed = !submit && status != 0
        let pipe = "\(transfer) \(direction) ep\(endpoint)"
        if summarize, bytes[31] != 0, !failed {
            if !submit {
                let key = "\(source) \(pipe)"
                var row = activity[key] ?? (source, pipe, 0, 0)
                row.count += 1
                row.bytes += UInt64(amount)
                activity[key] = row
            }
            return []
        }
        var detail = "\(pipe) · \(amount) B"
        var flags = [Event]()
        if failed { detail += String(format: " · status 0x%08x", status) }

        if bytes[31] == 0 && endpoint == 0 {
            let id = UInt64(bytes.little32(16)) | UInt64(bytes.little32(20)) << 32
            let key = Request(id: id, location: location, address: bytes[29])
            let requested = descriptors.removeValue(forKey: key)
            if submit {
                guard bytes.count - header >= 8 else { throw Failure("Truncated USB setup packet") }
                let setup = Array(bytes[header..<(header + 8)])
                detail += " · " + describeSetup(setup)
                if setup[0] == 0x80, setup[1] == 6, [1, 2].contains(setup[3]) {
                    // Bound state even when a capture omits every completion.
                    if descriptors.count >= 256 { descriptors.removeAll(keepingCapacity: true) }
                    descriptors[key] = setup[3]
                }
            } else if !failed, let requested, bytes.count - header >= 2, amount >= 2,
                      bytes[header + 1] == requested {
                let body = Array(bytes.dropFirst(header).prefix(Int(amount)))
                if requested == 1, body.count >= 18, body[0] == 18 {
                    detail += String(format: " · Device %04x:%04x", body.little16(8), body.little16(10))
                } else if requested == 2, body.count >= 9, body[0] == 9 {
                    let roles = configuration(body)
                    if !roles.isEmpty {
                        detail += " · " + Function.allCases.filter(roles.contains).map(\.rawValue).joined(separator: " + ")
                        flags = reviews(roles, at: source)
                    }
                }
            }
        }
        let kind: Event.Kind = failed ? .error : (submit ? .request : .complete)
        return [Event(kind, source, detail)] + flags
    }
}

private func describeSetup(_ setup: [UInt8]) -> String {
    let type = (setup[0] >> 5) & 3
    if type != 0 {
        let label = ["Standard", "Class", "Vendor", "Reserved"][Int(type)]
        return String(format: "%@ request 0x%02x", label, setup[1])
    }
    let value = setup.little16(2)
    switch setup[1] {
    case 0: return "GET_STATUS"
    case 1: return "CLEAR_FEATURE"
    case 3: return "SET_FEATURE"
    case 5: return "SET_ADDRESS \(value)"
    case 6:
        let names: [UInt8: String] = [1: "Device", 2: "Configuration", 3: "String", 4: "Interface",
                                     5: "Endpoint", 6: "Qualifier", 15: "BOS", 0x22: "Report"]
        return "GET_DESCRIPTOR " + (names[setup[3]] ?? String(format: "0x%02x", setup[3]))
    case 8: return "GET_CONFIGURATION"
    case 9: return "SET_CONFIGURATION \(value)"
    case 10: return "GET_INTERFACE"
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
