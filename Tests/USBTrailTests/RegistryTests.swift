import XCTest
@testable import usbtrail

final class RegistryTests: XCTestCase {
    func testPhysicalPortsAndApproval() {
        var empty = Snapshot()
        empty.addPort(["PortTypeDescription": "MagSafe 3", "PortNumber": 1, "ConnectionActive": true])
        XCTAssertTrue(empty.ports.isEmpty)
        empty.addPort(["PortTypeDescription": "USB-C", "PortNumber": 1, "ConnectionActive": false])
        var connected = Snapshot()
        connected.addPort(["PortTypeDescription": "USB-C", "PortNumber": 1, "ConnectionActive": true,
                           "TransportsActive": ["CC"], "UserAuthorizationStatusDescription": "Not Required"])
        XCTAssertEqual(connected.changes(from: empty).map(\.kind), [.plug])
        XCTAssertTrue(connected.changes(from: connected).isEmpty)
        XCTAssertEqual(empty.changes(from: connected).map(\.kind), [.unplug])
        let original = connected
        connected.addTransport(["ParentPortTypeDescription": "USB-C", "ParentPortNumber": 1,
                                "TransportTypeDescription": "USB3", "AuthenticationStatusDescription": "Failed"])
        let update = connected.changes(from: original)
        XCTAssertEqual(update.map(\.kind), [.link, .review])
        XCTAssertTrue(update.last?.detail.contains("authentication failed") == true)
    }

    func testShortConnectionAndExplicitDenial() {
        var earlier = Snapshot()
        earlier.ports[2] = Port(connected: false, connectionCount: 4)
        var later = earlier
        later.ports[2]?.connectionCount = 5
        XCTAssertEqual(later.changes(from: earlier).first?.detail, "Connection count rose by 1 between samples")
        later.ports[2] = Port(connected: true, authorization: "denied")
        XCTAssertEqual(later.changes(from: earlier).map(\.kind), [.plug, .review])
        later.ports[2] = Port(connected: true, authorization: "not required")
        XCTAssertEqual(later.changes(from: earlier).map(\.kind), [.plug])
    }

    func testIdentityAndSanitization() throws {
        let values: Properties = [
            "locationID": NSNumber(value: 0x02132000), "idVendor": NSNumber(value: 0x1209),
            "idProduct": NSNumber(value: 1), "kUSBAddress": 7, "USBSpeed": 4,
            "kUSBProductString": "Disk\u{1B}[0m\n\u{202e}", "USB Serial Number": "do-not-print"
        ]
        let device = try XCTUnwrap(Device(values, interfaces: [.storage, .keyboard]))
        var before = Snapshot()
        before.rootPorts[0x02100000] = 2
        var now = before
        now.devices[22] = device
        let events = now.changes(from: before)
        XCTAssertEqual(events.map(\.kind), [.attach, .review])
        XCTAssertEqual(events.first?.source, "USB-C 2 #7")
        XCTAssertTrue(device.summary.contains("1209:0001 · 5 Gb/s"))
        for unsafe in ["do-not-print", "\u{1B}", "\n", "\u{202e}"] {
            XCTAssertFalse(device.summary.contains(unsafe))
        }
        XCTAssertEqual(before.changes(from: now).map(\.kind), [.detach])
        var replacement = before
        replacement.devices[23] = device
        XCTAssertEqual(replacement.changes(from: now).map(\.kind), [.detach, .attach, .review])
    }

    func testOperationsAreBusDeltas() {
        var state = Snapshot()
        state.rootPorts[0x00100000] = 1
        state.operations[0] = 24
        XCTAssertTrue(state.changes(from: nil).isEmpty)
        var later = state
        later.operations[0] = 31
        XCTAssertEqual(later.changes(from: state), [Event(.activity, "USB-C 1", "+7 controller operations", port: 1)])
        XCTAssertTrue(state.changes(from: later).isEmpty)
    }

    func testDiskCountersRequireAContinuousUSBDevice() {
        var state = Snapshot()
        state.devices[12] = Device(location: 0x02100000, address: 3, product: "Disk", vendorID: 1,
                                   productID: 2, speed: nil, functions: [.storage])
        state.disks[8] = Snapshot.Disk(device: 12, read: 300, written: 600)
        var later = state
        later.disks[8] = Snapshot.Disk(device: 12, read: 920, written: 1600)
        XCTAssertEqual(later.changes(from: state), [Event(.activity, "Bus 2 #3", "Disk · 620 B read · 1000 B written")])
        XCTAssertTrue(state.changes(from: later).isEmpty)
        later.disks[8] = Snapshot.Disk(device: 15, read: 9000, written: 10000)
        XCTAssertTrue(later.changes(from: state).isEmpty)
    }

    func testDemo() throws {
        var events = [Event]()
        try demo { events.append($0) }
        XCTAssertEqual(events.map(\.kind), [.port, .plug, .request, .complete, .request, .complete,
                                          .attach, .review, .request, .complete, .detach, .unplug])
        XCTAssertTrue(events[3].detail.hasSuffix("Device 1209:0001"))
        XCTAssertTrue(events[7].detail.contains("Storage also exposes a keyboard"))
    }
}
