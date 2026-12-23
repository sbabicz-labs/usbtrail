import XCTest
@testable import usbtrail

final class PacketTests: XCTestCase {
    private func decode(_ bytes: [UInt8], original: UInt32? = nil) -> Event {
        let size = UInt32(bytes.count)
        let record = Event.Record(number: 1, timestampMicros: 100, capturedBytes: size, originalBytes: original ?? size)
        return bytes.withUnsafeBufferPointer { Packet.decode($0, link: 288, record: record) }
    }

    func testTokenFrameHubAndHandshake() {
        let token = decode([0x69, 0x87, 0xd8])
        XCTAssertEqual(token.kind, .packet)
        XCTAssertEqual(token.packet?.pid, "IN")
        XCTAssertEqual(token.packet?.address, 7)
        XCTAssertEqual(token.packet?.endpoint, 1)
        XCTAssertEqual(token.packet?.crcValid, true)
        XCTAssertEqual(decode([0xa5, 0xe4, 0x48]).packet?.frame, 228)
        let split = decode([0x78, 0x17, 0x02, 0x70])
        XCTAssertEqual(split.packet?.hub, 23)
        XCTAssertEqual(split.packet?.hubPort, 2)
        XCTAssertEqual(split.packet?.crcValid, true)
        for (byte, name): (UInt8, String) in [(0xd2, "ACK"), (0x5a, "NAK"), (0x96, "NYET"), (0x1e, "STALL")] {
            let handshake = decode([byte])
            XCTAssertEqual(handshake.packet?.pid, name)
            XCTAssertNil(handshake.packet?.crcValid)
            XCTAssertNil(handshake.packet?.address)
        }
    }

    func testDataChecksButNeverPrintsPayloadOrChecksum() throws {
        // CRC-16/USB check value for the standard "123456789" test vector.
        let data = [UInt8(0xc3)] + Array("123456789".utf8) + [0xc8, 0xb4]
        let packet = decode(data)
        XCTAssertEqual(packet.kind, .packet)
        XCTAssertEqual(packet.packet?.dataBytes, 9)
        XCTAssertEqual(packet.packet?.crcValid, true)
        XCTAssertEqual(packet.detail, "DATA0 · 9 B · CRC ok")
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(packet), encoding: .utf8))
        XCTAssertFalse(json.contains("123456789"))
        XCTAssertFalse(json.contains("b4c8"))
        XCTAssertEqual(decode([0x4b, 0, 0]).packet?.crcValid, true)
        XCTAssertEqual(decode([0x4b, 0, 1]).kind, .error)
    }

    func testMalformedPacketsStayBounded() {
        for bytes: [UInt8] in [[], [0], [0x69], [0x69, 0x87], [0x78, 0, 0], [0x5a, 1], [0xc3], [0xc3, 0],
                               [0x69, 0xb7, 0xdb], [0xc3] + [UInt8](repeating: 1, count: 1027)] {
            XCTAssertEqual(decode(bytes).kind, .error)
        }
        XCTAssertEqual(decode([0x69, 0xb7, 0xdb]).packet?.crcValid, false)
        XCTAssertEqual(decode([0x5a], original: 3).kind, .error)
        for byte in UInt8.min...UInt8.max {
            for size in 1...5 {
                XCTAssertNotNil(decode([UInt8](repeating: byte, count: size)).record)
            }
        }
    }

    func testAnalyzerPcapAndAllSpeedLinkTypes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for link: UInt8 in [32, 37, 38, 39] {
            let pcap: [UInt8] = [
                0xd4, 0xc3, 0xb2, 0xa1, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                255, 255, 0, 0, link, 1, 0, 0,
                1, 0, 0, 0, 8, 0, 0, 0, 3, 0, 0, 0, 3, 0, 0, 0, 0x69, 0xb7, 0xdb,
                1, 0, 0, 0, 9, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0x5a
            ]
            try Data(pcap).write(to: file)
            let capture = try Capture(file: file.path)
            XCTAssertTrue(capture.isAnalyzer)
            XCTAssertThrowsError(try capture.restrictToPorts([0x02100000]))
            var events = [Event]()
            _ = try capture.drain(on: Snapshot()) { row, _ in events.append(row) }
            XCTAssertEqual(events.map(\.kind), [.error, .packet])
            XCTAssertEqual(events.map(\.record?.number), [1, 2])
            XCTAssertEqual(events.map(\.record?.timestampMicros), [1_000_008, 1_000_009])
            XCTAssertEqual(events[1].packet?.pid, "NAK")
            XCTAssertNil(events[1].transfer)
        }
    }
}
