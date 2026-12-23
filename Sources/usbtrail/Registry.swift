import CPCap
import Foundation
import IOKit

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

typealias Properties = [String: Any]

private func properties(_ entry: io_object_t) -> Properties? {
    var values: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(entry, &values, kCFAllocatorDefault, 0) == KERN_SUCCESS else {
        return nil
    }
    return values?.takeRetainedValue() as? Properties
}

private func services(_ name: String, _ read: (io_object_t, Properties) -> Void) throws {
    var iterator: io_iterator_t = 0
    let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator)
    guard result == KERN_SUCCESS else { throw Failure("Cannot read \(name) from IOKit (\(result))") }
    defer { IOObjectRelease(iterator) }
    while case let entry = IOIteratorNext(iterator), entry != 0 {
        defer { IOObjectRelease(entry) }
        if let values = properties(entry) { read(entry, values) }
    }
}

private func eachInterface(_ entry: io_object_t, visit: (io_object_t, Properties) -> Void) {
    var iterator: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    while case let child = IOIteratorNext(iterator), child != 0 {
        defer { IOObjectRelease(child) }
        if IOObjectConformsTo(child, "IOUSBHostInterface") != 0, let values = properties(child) {
            visit(child, values)
        }
    }
}

private func interfaces(_ entry: io_object_t) -> Set<Function> {
    var found = Set<Function>()
    eachInterface(entry) { _, values in
        guard let code = values["bInterfaceClass"] as? Int else { return }
        found.insert(Function(code, values["bInterfaceSubClass"] as? Int ?? 0,
                              values["bInterfaceProtocol"] as? Int ?? 0))
    }
    return found
}

func endpoints(for id: UInt64) -> [Endpoint] {
    let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
    guard entry != 0 else { return [] }
    defer { IOObjectRelease(entry) }
    // IOKit can return the entire device's endpoints on each interface.
    var found = [UInt8: Endpoint]()
    var rows = [USBTrailEndpoint](repeating: USBTrailEndpoint(), count: 30)
    eachInterface(entry) { child, values in
        guard let alternate = values["bAlternateSetting"] as? UInt8 else { return }
        let count = rows.withUnsafeMutableBufferPointer {
            usbtrailEndpoints(child, alternate, $0.baseAddress, $0.count)
        }
        for row in rows.prefix(count) {
            found[row.address] = Endpoint(address: row.address, type: Endpoint.types[Int(row.type)],
                                          maxPacketBytes: row.maxPacket & 0x7ff, interval: row.interval,
                                          direction: row.address & 0x80 == 0 ? "OUT" : "IN")
        }
    }
    return found.values.sorted { $0.address < $1.address }
}

extension Device {
    init?(_ values: Properties, interfaces: Set<Function>) {
        guard values["Built-In"] as? Bool != true,
              let location = values["locationID"] as? UInt32,
              let vendor = values["idVendor"] as? UInt16,
              let productID = values["idProduct"] as? UInt16 else { return nil }
        let name = clean(values["kUSBProductString"] as? String ?? values["USB Product Name"] as? String ?? "")
        var functions = interfaces
        if functions.isEmpty, let code = values["bDeviceClass"] as? Int, code != 0, code != 0xef {
            functions.insert(Function(code, values["bDeviceSubClass"] as? Int ?? 0,
                                      values["bDeviceProtocol"] as? Int ?? 0))
        }
        // The legacy Device Speed and the newer USBSpeed use different IOKit enums.
        let speeds = ["1.5 Mb/s", "12 Mb/s", "480 Mb/s", "5 Gb/s", "10 Gb/s", "20 Gb/s"]
        var speed: String?
        if let raw = values["USBSpeed"] as? Int, (1...6).contains(raw) {
            speed = speeds[[1, 0, 2, 3, 4, 5][raw - 1]]
        } else if let raw = values["Device Speed"] as? Int, speeds.indices.contains(raw) {
            speed = speeds[raw]
        }
        self.init(location: location, address: values["kUSBAddress"] as? Int ?? values["USB Address"] as? Int,
                  product: name.isEmpty ? "USB device" : name, vendorID: Int(vendor),
                  productID: Int(productID), speed: speed, functions: functions)
    }
}

extension Snapshot {
    mutating func addPort(_ values: Properties) {
        guard values["PortTypeDescription"] as? String == "USB-C",
              let number = values["PortNumber"] as? Int,
              let connected = values["ConnectionActive"] as? Bool else { return }
        var port = Port(connected: connected, connectionCount: values["ConnectionCount"] as? UInt64)
        if connected {
            port.transports = (values["TransportsActive"] as? [String] ?? []).map(clean).sorted()
            port.blocked = (values["TransportsUnauthorized"] as? [String] ?? []).map(clean).sorted()
            if let status = values["UserAuthorizationStatusDescription"] as? String {
                port.authorization = clean(status).lowercased()
            }
        }
        ports[number] = port
    }

    mutating func addTransport(_ values: Properties) {
        guard values["ParentPortTypeDescription"] as? String == "USB-C",
              let number = values["ParentPortNumber"] as? Int, ports[number]?.connected == true,
              let transport = values["TransportTypeDescription"] as? String,
              let status = values["AuthenticationStatusDescription"] as? String,
              ["failed", "authentication failed"].contains(status.lowercased()) else { return }
        ports[number]?.failedAuthentication.append(clean(transport))
    }

    private mutating func addDisks(under entry: io_object_t, device: UInt64) {
        var iterator: io_iterator_t = 0
        let recursive = IOOptionBits(kIORegistryIterateRecursively)
        let result = IORegistryEntryCreateIterator(entry, kIOServicePlane, recursive, &iterator)
        guard result == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            var id: UInt64 = 0
            guard IOObjectConformsTo(child, "IOBlockStorageDriver") != 0,
                  IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS,
                  let stats = properties(child)?["Statistics"] as? Properties,
                  let read = stats["Bytes (Read)"] as? UInt64,
                  let written = stats["Bytes (Write)"] as? UInt64 else { continue }
            disks[id] = Disk(device: device, read: read, written: written)
        }
    }

    static func current() throws -> Snapshot {
        var state = Snapshot()
        try services("IOPort") { _, values in state.addPort(values) }
        try services("IOPortTransportState") { _, values in state.addTransport(values) }
        try services("IOPortFeaturePowerSource") { _, values in
            guard values["ParentPortTypeDescription"] as? String == "USB-C",
                  let number = values["ParentPortNumber"] as? Int,
                  let option = values["WinningPowerSourceOption"] as? Properties,
                  let power = option["Max Power (mW)"] as? Double, power > 0 else { return }
            state.ports[number]?.power = String(format: "up to %.1f W", power / 1000)
        }
        try services("AppleUSBHostPort") { _, values in
            guard let location = values["locationID"] as? UInt32,
                  let data = values["usb-c-port-number"] as? Data, data.count == 4 else { return }
            let number = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            state.rootPorts[location & 0xfff00000] = Int(number)
        }
        try services("AppleUSBHostController") { _, values in
            guard let location = values["locationID"] as? UInt32,
                  let stats = values["controller-statistics"] as? Properties,
                  let count = stats["kControllerStatIOCount"] as? UInt64 else { return }
            state.operations[location >> 24] = count
        }
        try services("IOUSBHostDevice") { entry, values in
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { return }
            state.devices[id] = Device(values, interfaces: interfaces(entry))
            if state.devices[id]?.functions.contains(.storage) == true {
                state.addDisks(under: entry, device: id)
            }
        }
        return state
    }
}
