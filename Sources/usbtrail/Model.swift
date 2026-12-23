import Foundation

// USB strings come from the accessory. Never let one control the terminal or reorder text.
func clean(_ value: String) -> String {
    var result = ""
    for scalar in value.unicodeScalars.prefix(64) {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse:
            result.append("?")
        default:
            result.unicodeScalars.append(scalar)
        }
    }
    return result.trimmingCharacters(in: .whitespaces)
}

struct Event: Equatable, Encodable {
    enum Kind: String, Encodable {
        case port = "PORT", plug = "PLUG", unplug = "UNPLUG", link = "LINK"
        case device = "DEVICE", attach = "ATTACH", detach = "DETACH", change = "CHANGE"
        case activity = "I/O", request = "SUBMIT", complete = "DONE", error = "ERROR"
        case review = "REVIEW", info = "INFO", endpoint = "ENDPOINT", packet = "PACKET"
    }

    struct Record: Equatable, Encodable {
        let number: UInt64
        let timestampMicros: Int64
        let capturedBytes: UInt32
        let originalBytes: UInt32
        var interface: String?
    }

    struct Transfer: Equatable, Encodable {
        let bus: UInt32
        let address: UInt8
        let endpoint: UInt8
        let type: String
        let direction: String
        var bytes: UInt64
        let status: UInt32
        var count = 1
        var endpointAddress: UInt8?
        var speed: String?
        var isoFrames: UInt32?
        var submittedRecord: UInt64?
        var requestedBytes: UInt32?
        var elapsedMicroseconds: Int64?
        var setup: Setup?
    }

    let kind: Kind
    let source: String
    let detail: String

    let port: Int?
    let link: Port?
    let device: Device?
    var record: Record?
    var packet: Packet?
    var endpoint: Endpoint?
    var synthetic: Bool?
    var transfer: Transfer?
    var timestamp: Double?

    init(_ kind: Kind, _ source: String, _ detail: String, port: Int? = nil,
         link: Port? = nil, device: Device? = nil) {
        self.port = port
        self.link = link
        self.device = device
        self.kind = kind
        self.source = source
        self.detail = detail
    }
}

enum Function: String, CaseIterable, Encodable {
    case storage = "Storage", keyboard = "Boot keyboard", mouse = "Boot mouse", hid = "HID"
    case network = "Network", comm = "Communications", data = "CDC data"
    case audio = "Audio", video = "Video", camera = "Imaging", printer = "Printer"
    case hub = "Hub", card = "Smart card", vendor = "Vendor-specific", other = "Other"

    private static let classes: [Int: Function] = [
        1: .audio, 2: .comm, 3: .hid, 6: .camera, 7: .printer, 8: .storage, 9: .hub,
        10: .data, 11: .card, 14: .video, 255: .vendor
    ]

    init(_ code: Int, _ subclass: Int, _ proto: Int) {
        switch (code, subclass, proto) {
        case (2, 6, _), (2, 12, _), (2, 13, _), (0xe0, 1, 3): self = .network
        case (3, 1, 1): self = .keyboard
        case (3, 1, 2): self = .mouse
        default: self = Self.classes[code] ?? .other
        }
    }
}

func reviews(_ functions: Set<Function>, at source: String, port: Int?) -> [Event] {
    var events = [Event]()
    if functions.contains(.keyboard) {
        let role = functions.contains(.storage) ? "Storage also exposes a keyboard" : "Keyboard input possible"
        events.append(Event(.review, source, "\(role) · verify you expected input", port: port))
    }
    if functions.contains(.network) {
        events.append(Event(.review, source, "Network interface · check before trusting a new route", port: port))
    }
    return events
}

struct Port: Equatable, Encodable {
    let connected: Bool
    var connectionCount: UInt64?
    var transports: [String] = []
    var authorization: String?
    var blocked: [String] = []
    var power: String?
    var failedAuthentication: [String] = []

    var summary: String {
        guard connected else { return "Idle" }
        var fields = [transports.isEmpty ? "Connected" : transports.joined(separator: " + ")]
        if let power { fields.append(power) }
        if let authorization { fields.append("approval \(authorization)") }
        return fields.joined(separator: " · ")
    }

    func events(_ kind: Event.Kind, at number: Int) -> [Event] {
        let source = "USB-C \(number)"
        var events = [Event(kind, source, summary, port: number, link: self)]
        guard connected else { return events }
        if !blocked.isEmpty {
            events.append(Event(.review, source, "Not authorized · \(blocked.joined(separator: ", "))", port: number))
        } else if let authorization, ["denied", "unauthorized", "blocked"].contains(authorization) {
            events.append(Event(.review, source, "macOS reported accessory access \(authorization)", port: number))
        }
        for transport in failedAuthentication {
            let detail = "\(transport) authentication failed · verify the accessory"
            events.append(Event(.review, source, detail, port: number))
        }
        return events
    }
}

struct Endpoint: Equatable, Encodable {
    static let types = ["CTRL", "ISO", "BULK", "INTR"]
    let address: UInt8
    let type: String
    let maxPacketBytes: UInt16
    let interval: UInt8

    let direction: String

    var detail: String {
        let pipe = String(format: "0x%02x", address) + " \(type) \(direction)"
        return "\(pipe) · max \(maxPacketBytes) B" + (interval == 0 ? "" : " · bInterval \(interval)")
    }
}

struct Device: Equatable, Encodable {
    let location: UInt32
    let address: Int?
    let product: String
    let vendorID: Int
    let productID: Int
    let speed: String?
    let functions: Set<Function>

    var summary: String {
        var fields = [product, String(format: "%04x:%04x", vendorID, productID)]
        if let speed { fields.append(speed) }
        if !functions.isEmpty {
            fields.append(Function.allCases.filter(functions.contains).map(\.rawValue).joined(separator: " + "))
        }
        return fields.joined(separator: " · ")
    }
}

struct Snapshot {
    var ports: [Int: Port] = [:]
    var devices: [UInt64: Device] = [:]
    var rootPorts: [UInt32: Int] = [:]
    var operations: [UInt32: UInt64] = [:]
    struct Disk {
        let device: UInt64
        let read: UInt64
        let written: UInt64
    }
    var disks: [UInt64: Disk] = [:]

    func source(_ location: UInt32, _ address: Int?) -> String {
        // The high byte is the bus, then one nibble per hub tier.
        let root = location & 0xfff00000
        let port = rootPorts[root].map { "USB-C \($0)" } ?? "Bus \(location >> 24)"
        return port + (address.map { " #\($0)" } ?? "")
    }

    func changes(from before: Snapshot?, endpoints: (UInt64) -> [Endpoint] = { _ in [] }) -> [Event] {
        let old = before ?? Snapshot()
        var events = [Event]()
        for id in old.devices.keys.sorted() where devices[id] == nil {
            if let device = old.devices[id] {
                events.append(Event(.detach, old.source(device.location, device.address), device.product,
                                    port: old.rootPorts[device.location & 0xfff00000], device: device))
            }
        }
        for number in ports.keys.sorted() {
            guard let port = ports[number], port != old.ports[number] else { continue }
            let kind: Event.Kind
            if let previous = old.ports[number] {
                if previous.connected == port.connected, let count = port.connectionCount,
                   let last = previous.connectionCount, count > last {
                    let detail = "Connection count rose by \(count - last) between samples"
                    events.append(Event(.info, "USB-C \(number)", detail, port: number))
                }
                kind = previous.connected == port.connected ? .link : (port.connected ? .plug : .unplug)
            } else {
                kind = .port
            }
            events += port.events(kind, at: number)
        }
        for id in devices.keys.sorted() {
            guard let device = devices[id], device != old.devices[id] else { continue }
            let source = source(device.location, device.address)
            let kind: Event.Kind = before == nil ? .device : (old.devices[id] == nil ? .attach : .change)
            let port = rootPorts[device.location & 0xfff00000]
            events.append(Event(kind, source, device.summary, port: port, device: device))
            for endpoint in endpoints(id) {
                var event = Event(.endpoint, source, endpoint.detail, port: port)
                event.endpoint = endpoint
                events.append(event)
            }
            if old.devices[id]?.functions != device.functions {
                events += reviews(device.functions, at: source, port: port)
            }
        }
        return events + activity(from: old)
    }

    func solePort(on bus: UInt32) -> Int? {
        let mapped = Set(rootPorts.filter { $0.key >> 24 == bus }.values)
        guard mapped.count == 1, let port = mapped.first else { return nil }
        for device in devices.values where device.location >> 24 == bus {
            if rootPorts[device.location & 0xfff00000] != port { return nil }
        }
        return port
    }

    private func activity(from old: Snapshot) -> [Event] {
        var events = [Event]()
        for id in disks.keys.sorted() {
            guard let now = disks[id], let last = old.disks[id], now.device == last.device,
                  let device = devices[now.device], now.read >= last.read, now.written >= last.written,
                  now.read != last.read || now.written != last.written else { continue }
            events.append(Event(.activity, source(device.location, device.address),
                                "Disk · \(now.read - last.read) B read · \(now.written - last.written) B written",
                                port: rootPorts[device.location & 0xfff00000]))
        }
        for bus in operations.keys.sorted() {
            guard let value = operations[bus], let last = old.operations[bus], value > last else { continue }
            let port = solePort(on: bus)
            let source = port.map { "USB-C \($0)" } ?? "Bus \(bus)"
            events.append(Event(.activity, source, "+\(value - last) controller operations", port: port))
        }
        return events
    }
}
