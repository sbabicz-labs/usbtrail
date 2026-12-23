import Foundation

// Synthetic registry changes and Darwin transfers go through the same path as live data.
func demo(_ emit: (Event) -> Void) throws {
    var state = Snapshot()
    state.rootPorts[0x02100000] = 2
    state.ports[2] = Port(connected: false)
    var previous: Snapshot?
    func update() {
        state.changes(from: previous).forEach(emit)
        previous = state
    }
    update()
    state.ports[2] = Port(connected: true, transports: ["CC", "USB3"], authorization: "granted")
    update()

    var decoder = Transfers()
    func packet(_ stage: UInt8, _ type: UInt8, _ endpoint: UInt8, _ size: UInt16, _ body: [UInt8] = []) throws {
        var header = [UInt8](repeating: 0, count: 32)
        header[1] = 1
        header[2] = 32
        header[3] = stage
        header[4] = UInt8(truncatingIfNeeded: size)
        header[5] = UInt8(size >> 8)
        header[16] = 1
        header[26...31] = [0x10, 2, 3, 4, endpoint, type]
        try decoder.decode(header + body, on: state).forEach(emit)
    }
    try packet(0, 0, 0x80, 18, [0x80, 6, 0, 1, 0, 0, 18, 0])
    try packet(1, 0, 0x80, 18, [18, 1, 0, 3, 0, 0, 0, 9, 9, 18, 1, 0, 0, 1, 1, 2, 3, 1])
    try packet(0, 0, 0, 0, [0, 9, 1, 0, 0, 0, 0, 0])
    try packet(1, 0, 0, 0)
    state.devices[1] = Device(location: 0x02100000, address: 4, product: "Field drive",
                              vendorID: 0x1209, productID: 1, speed: "5 Gb/s", functions: [.storage, .keyboard])
    update()
    try packet(0, 2, 0x81, 4096)
    try packet(1, 2, 0x81, 4096)
    state.devices.removeAll()
    state.ports[2] = Port(connected: false)
    update()
}
