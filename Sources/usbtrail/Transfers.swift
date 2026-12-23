import Foundation

// See LINKTYPE_USB_DARWIN. The operation ID occupies bytes 16...23 on macOS.
struct Setup: Equatable, Encodable {
    let bmRequestType: UInt8
    let bRequest: UInt8
    let wValue: UInt16?
    let wIndex: UInt16?
    let wLength: UInt16

    init(_ bytes: [UInt8]) {
        bmRequestType = bytes[0]
        bRequest = bytes[1]
        // Class and vendor requests may encode private data in the parameter fields.
        let standard = bmRequestType & 0x60 == 0
        wValue = standard ? bytes.little16(2) : nil
        wIndex = standard ? bytes.little16(4) : nil
        wLength = bytes.little16(6)
    }

    var fields: String {
        var result = String(format: "bm=%02x req=%02x", bmRequestType, bRequest)
        if let wValue, let wIndex { result += String(format: " val=%04x idx=%04x", wValue, wIndex) }
        return result + " len=\(wLength)"
    }
}

struct Transfers {
    private struct Request: Hashable {
        let id: UInt64
        let location: UInt32
        let address: UInt8
        let endpoint: UInt8
        let type: UInt8
    }

    private struct Pending {
        let record: Event.Record?
        let amount: UInt32
        let setup: Setup?
    }

    private var pending: [Request: Pending] = [:]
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

    mutating func decode(_ bytes: [UInt8], on state: Snapshot, record: Event.Record? = nil) throws -> [Event] {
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
        let transfer = Endpoint.types[Int(bytes[31])]
        let source = state.source(location, Int(bytes[29]))
        let port = state.rootPorts[location & 0xfff00000]
        let failed = !submit && status != 0
        let pipe = "\(transfer) \(direction) ep\(endpoint)"
        var metadata = Event.Transfer(bus: location >> 24, address: bytes[29], endpoint: endpoint, type: transfer,
                                      direction: direction, bytes: UInt64(amount), status: status)
        metadata.endpointAddress = bytes[30]
        let speeds = ["low", "full", "high", "super", "superPlus"]
        if Int(bytes[28]) < speeds.count { metadata.speed = speeds[Int(bytes[28])] }
        if bytes[31] == 1 { metadata.isoFrames = bytes.little32(12) }
        if summarize, bytes[31] != 0, !failed {
            if !submit { group(metadata, location: location, source: source, pipe: pipe, port: port) }
            return []
        }

        let control = bytes[31] == 0 && endpoint == 0
        var operation = ""
        if submit && control {
            guard bytes.count - header >= 8 else { throw Failure("Truncated USB setup packet") }
            let setup = Array(bytes[header..<(header + 8)])
            metadata.setup = Setup(setup)
            operation = " · " + describeSetup(setup)
        }

        let key = Request(id: UInt64(bytes.little32(16)) | UInt64(bytes.little32(20)) << 32,
                          location: location, address: bytes[29], endpoint: bytes[30], type: bytes[31])
        let prior = correlate(key, submit: submit, transfer: &metadata, record: record)
        var detail = description(metadata, pipe: pipe, failed: failed, record: record) + operation
        var flags = [Event]()
        if !submit, !failed, let setup = prior?.setup {
            let roles = descriptor(bytes, header: header, request: setup, detail: &detail)
            flags = reviews(roles, at: source, port: port)
        }
        let kind: Event.Kind = failed ? .error : (submit ? .request : .complete)
        var event = Event(kind, source, detail, port: port)
        event.record = record
        event.transfer = metadata
        return [event] + flags
    }

    private mutating func group(_ transfer: Event.Transfer, location: UInt32, source: String,
                                pipe: String, port: Int?) {
        let key = "\(location) \(source) \(pipe)"
        var total = transfer
        if let prior = activity[key] {
            total.count += prior.transfer.count
            total.bytes += prior.transfer.bytes
        }
        total.isoFrames = nil
        activity[key] = Activity(source: source, pipe: pipe, port: port, transfer: total)
    }

    private func description(_ metadata: Event.Transfer, pipe: String, failed: Bool, record: Event.Record?) -> String {
        var detail = "\(pipe) · \(metadata.bytes) B"
        if let frames = metadata.isoFrames { detail += " · \(frames) frames" }
        if failed { detail += String(format: " · status 0x%08x", metadata.status) }
        if let record, record.capturedBytes < record.originalBytes {
            detail += " · truncated \(record.capturedBytes)/\(record.originalBytes) B"
        }
        if let number = metadata.submittedRecord {
            detail += " · #\(number)"
            if let delay = metadata.elapsedMicroseconds { detail += " +\(delay) µs" }
            if let requested = metadata.requestedBytes, requested != metadata.bytes {
                detail += " (\(requested) B requested)"
            }
        }
        return detail
    }

    private mutating func correlate(_ key: Request, submit: Bool, transfer: inout Event.Transfer,
                                    record: Event.Record?) -> Pending? {
        // Keep opaque operation IDs in memory only. Files may omit every completion.
        if submit {
            if pending.count >= 4096 { pending.removeAll(keepingCapacity: true) }
            pending[key] = Pending(record: record, amount: UInt32(transfer.bytes), setup: transfer.setup)
            return nil
        }
        guard let prior = pending.removeValue(forKey: key) else { return nil }
        if let start = prior.record, let record {
            transfer.submittedRecord = start.number
            transfer.requestedBytes = prior.amount
            if record.timestampMicros >= start.timestampMicros {
                transfer.elapsedMicroseconds = record.timestampMicros - start.timestampMicros
            }
        }
        return prior
    }

    private func descriptor(_ bytes: [UInt8], header: Int, request: Setup, detail: inout String) -> Set<Function> {
        guard request.bmRequestType == 0x80, request.bRequest == 6, let value = request.wValue else { return [] }
        let kind = UInt8(value >> 8)
        let limit = min(Int(bytes.little32(4)), Int(request.wLength))
        let body = Array(bytes.dropFirst(header).prefix(limit))
        guard body.count >= 2, body[1] == kind else { return [] }
        if kind == 1, body.count >= 18, body[0] == 18 {
            detail += String(format: " · Device %04x:%04x", body.little16(8), body.little16(10))
        } else if kind == 2, body.count >= 9, body[0] == 9 {
            let roles = configuration(body)
            if !roles.isEmpty {
                let names = Function.allCases.filter(roles.contains).map(\.rawValue)
                detail += " · " + names.joined(separator: " + ")
                return roles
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
