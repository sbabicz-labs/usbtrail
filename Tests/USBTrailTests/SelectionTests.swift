import XCTest
@testable import usbtrail

final class SelectionTests: XCTestCase {
    func testConnectedPortsAndSharedController() throws {
        var state = Snapshot()
        state.ports = [1: Port(connected: false), 2: Port(connected: true), 3: Port(connected: true)]
        state.rootPorts = [0x02100000: 2, 0x02200000: 2, 0x02300000: 3]
        state.operations = [2: 100]
        for (id, location): (UInt64, UInt32) in [(1, 0x02135000), (2, 0x02300000), (3, 0x04100000)] {
            state.devices[id] = Device(location: location, address: 3, product: "Disk \(id)",
                                       vendorID: 1, productID: 2, speed: nil, functions: [.storage])
            state.disks[id] = Snapshot.Disk(device: id, read: 123, written: 456)
        }
        XCTAssertEqual(try state.selecting(port: nil, connected: true).ports.keys.sorted(), [2, 3])
        XCTAssertTrue(try state.selecting(port: 1, connected: true).changes(from: nil).isEmpty)
        let selected = try state.selecting(port: 2)
        XCTAssertEqual(selected.changes(from: nil).map(\.port), [2, 2])
        let endpoints = selected.changes(from: nil) { id in
            XCTAssertEqual(id, 1)
            return [Endpoint(address: 0x81, type: "INTR", maxPacketBytes: 8, interval: 8, direction: "IN")]
        }
        XCTAssertEqual(endpoints.last?.kind, .endpoint)
        XCTAssertEqual(endpoints.last?.port, 2)
        XCTAssertEqual(endpoints.last?.detail, "0x81 INTR IN · max 8 B · bInterval 8")
        XCTAssertTrue(selected.changes(from: selected) { _ in
            XCTFail("Do not query unchanged devices during polling")
            return []
        }.isEmpty)
        XCTAssertEqual(Array(selected.devices.keys), [1])
        XCTAssertEqual(Array(selected.disks.keys), [1])
        XCTAssertTrue(selected.operations.isEmpty)
        XCTAssertThrowsError(try state.selecting(port: 99))
    }

    func testAnUnmappedDevicePreventsAttributingBusTotalsToOnePort() throws {
        var state = Snapshot()
        state.rootPorts = [0x02100000: 2]
        state.operations = [2: 21]
        state.devices[1] = Device(location: 0x02200000, address: 5, product: "Extra device",
                                  vendorID: 1, productID: 2, speed: nil, functions: [])
        var later = state
        later.operations[2] = 31
        XCTAssertEqual(later.changes(from: state).first?.source, "Bus 2")
        XCTAssertTrue(try later.selecting(port: 2).operations.isEmpty)
    }

    func testCaptureFilterMatchesOnlySelectedRoutesAndTheirHubs() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var pcap: [UInt8] = [
            0xd4, 0xc3, 0xb2, 0xa1, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            255, 255, 0, 0, 10, 1, 0, 0
        ]
        let routes: [UInt32] = [0x01100000, 0x02100000, 0x02300000, 0x02134000, 0x02200000]
        for (index, location) in routes.enumerated() {
            pcap += [1, 0, 0, 0, 0, 0, 0, 0, 32, 0, 0, 0, 32, 0, 0, 0]
            var record = [UInt8](repeating: 0, count: 32)
            record[0...3] = [0, 1, 32, 1]
            record[24...27] = ArraySlice(withUnsafeBytes(of: location.littleEndian, Array.init))
            record[29...31] = [UInt8(index + 1), 0x81, 2]
            pcap += record
        }
        try Data(pcap).write(to: file)
        let capture = try Capture(file: file.path)
        XCTAssertThrowsError(try capture.restrictToPorts([]))
        var state = Snapshot()
        state.rootPorts = [0x02100000: 2, 0x02200000: 2]
        try capture.restrictToPorts(Set(state.rootPorts.keys))
        var events = [Event]()
        let count = try capture.drain(on: state) { event, _ in events.append(event) }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(events.map(\.port), [2, 2, 2])
        XCTAssertEqual(events.map(\.transfer?.address), [2, 4, 5])
    }

    func testOptionsAndSavedSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = Settings(directory: directory)
        XCTAssertNil(try settings.read().port)
        try settings.save(.init(port: 2))
        XCTAssertEqual(try settings.read().port, 2)
        let once = try Options(["watch", "--port", "all", "--seconds", "2", "--all", "--json"])
        XCTAssertTrue(once.portSpecified && once.port == nil && once.json && once.individual)
        XCTAssertEqual(once.seconds, 2)
        XCTAssertEqual(try Options(["list", "--connected", "--port", "3"]).port, 3)
        XCTAssertEqual(try settings.read().port, 2)
        try settings.save(.init())
        XCTAssertNil(try settings.read().port)
        for bad in ["{\"port\":0}", "{\"ports\":2}", "{\"port\":null}", "{\"port\":true}", "garbage",
                    "{\"demo\":null}", "{\"demo\":1}", "{\"demo\":\"on\"}", "{\"demo\":false,\"other\":0}"] {
            try Data(bad.utf8).write(to: settings.url)
            XCTAssertThrowsError(try settings.read())
        }
        for bad in [["--port"], ["--port", "-1"], ["--port", "0"], ["--port", "2", "--port", "all"],
                    ["--seconds", "0"], ["--connected"], ["read", "other.pcap", "--port", "2"]] {
            XCTAssertThrowsError(try Options(bad))
        }
    }

    func testDemoRequiresOptInAndPreservesExistingPort() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = Settings(directory: directory)
        XCTAssertNotEqual(try settings.read().demo, true)
        try settings.save(.init(port: 2))
        let enabled = try settings.configure(Options(["config", "--demo", "on"]))
        XCTAssertEqual(enabled, .init(port: 2, demo: true))
        XCTAssertEqual(try settings.configure(Options(["config", "--port", "3"])), .init(port: 3, demo: true))
        _ = try settings.configure(Options(["config", "--demo", "off"]))
        XCTAssertEqual(try settings.read(), .init(port: 3, demo: false))
        let reset = try settings.configure(Options(["config", "--port", "all"]))
        XCTAssertEqual(reset, .init(demo: false))
        XCTAssertTrue(try Options([]).individual)
        XCTAssertTrue(try Options(["watch", "--packets"]).individual)
        XCTAssertFalse(try Options(["watch", "--summary"]).individual)
        for args in [["config", "--demo"], ["config", "--demo", "yes"], ["watch", "--demo", "on"],
                     ["config", "--demo", "off", "--demo", "on"], ["--summary", "--packets"],
                     ["--summary", "--all"], ["read", "file", "--summary"], ["demo", "--packets"]] {
            XCTAssertThrowsError(try Options(args))
        }
    }

    func testBrokenLinkAndOversizedSettingsNeverSelectAllPorts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = Settings(directory: directory)
        try settings.save(.init(port: 2))
        try Data(("{}" + String(repeating: " ", count: 4096)).utf8).write(to: settings.url)
        XCTAssertThrowsError(try settings.read())
        try FileManager.default.removeItem(at: settings.url)
        try FileManager.default.createSymbolicLink(at: settings.url,
                                                   withDestinationURL: directory.appendingPathComponent("missing"))
        XCTAssertThrowsError(try settings.read())
        try settings.save(.init(port: 2))
        XCTAssertEqual(try settings.read().port, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("missing").path))
    }

    func testMachineEventsIncludeStructuredEvidence() throws {
        var events = [Event]()
        try demo { events.append($0) }
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(events)) as? [Properties])
        XCTAssertTrue(rows.allSatisfy { $0["port"] as? Int == 2 })
        let attach = try XCTUnwrap(rows.first { $0["kind"] as? String == "ATTACH" }?["device"] as? Properties)
        XCTAssertEqual(Set(attach["functions"] as? [String] ?? []), ["Storage", "Boot keyboard"])
        let bulk = try XCTUnwrap(rows.compactMap { $0["transfer"] as? Properties }.last)
        XCTAssertEqual(bulk["bytes"] as? Int, 4096)
        XCTAssertEqual(bulk["direction"] as? String, "IN")
    }
}
