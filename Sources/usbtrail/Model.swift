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
        case review = "REVIEW", info = "INFO"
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
    }

    let kind: Kind
    let source: String
    let detail: String

    let port: Int?
    let link: Port?
    let device: Device?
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

    init(_ code: Int, _ subclass: Int, _ proto: Int) {
        switch (code, subclass, proto) {
        case (1, _, _): self = .audio
        case (2, 6, _), (2, 12, _), (2, 13, _), (0xe0, 1, 3): self = .network
        case (2, _, _): self = .comm
        case (3, 1, 1): self = .keyboard
        case (3, 1, 2): self = .mouse
        case (3, _, _): self = .hid
        case (6, _, _): self = .camera
        case (7, _, _): self = .printer
        case (8, _, _): self = .storage
        case (9, _, _): self = .hub
        case (10, _, _): self = .data
        case (11, _, _): self = .card
        case (14, _, _): self = .video
        case (255, _, _): self = .vendor
        default: self = .other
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
            events.append(Event(.review, source, "\(transport) authentication failed · verify the accessory", port: number))
        }
        return events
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
    var disks: [UInt64: (device: UInt64, read: UInt64, written: UInt64)] = [:]

    func source(_ location: UInt32, _ address: Int?) -> String {
        // The high byte is the bus, then one nibble per hub tier.
        let root = location & 0xfff00000
        let port = rootPorts[root].map { "USB-C \($0)" } ?? "Bus \(location >> 24)"
        return port + (address.map { " #\($0)" } ?? "")
    }

    func changes(from before: Snapshot?) -> [Event] {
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
                    events.append(Event(.info, "USB-C \(number)", "Connection count rose by \(count - last) between samples", port: number))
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
            if old.devices[id]?.functions != device.functions {
                events += reviews(device.functions, at: source, port: port)
            }
        }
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
            let mapped = Set(rootPorts.filter { $0.key >> 24 == bus }.values)
            let source = mapped.count == 1 ? "USB-C \(mapped.first!)" : "Bus \(bus)"
            events.append(Event(.activity, source, "+\(value - last) controller operations", port: mapped.count == 1 ? mapped.first : nil))
        }
        return events
    }
}
