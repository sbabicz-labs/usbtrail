import XCTest
@testable import usbtrail

final class TransferTests: XCTestCase {
    private let state = Snapshot()
    private var decoder = Transfers()

    private func frame(_ body: [UInt8], name: UInt8 = 4, reply: Bool = false,
                       endpointType: UInt8 = 0, header: Int = 40, status: UInt8 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: header)
        bytes[0...4] = [1, 1, UInt8(header), reply ? 1 : 0, UInt8(body.count)]
        bytes[8] = status
        bytes[16] = 42
        bytes[27...31] = [1, 3, name, endpointType == 0 ? 0x80 : 0x82, endpointType]
        return bytes + body
    }

    func testControlCorrelationAndNoPayloads() throws {
        let descriptor: [UInt8] = [
            9, 2, 27, 0, 2, 1, 0, 128, 50,
            9, 4, 0, 0, 2, 8, 6, 80, 0,
            9, 4, 1, 0, 1, 3, 1, 1, 0
        ]
        let request = frame([128, 6, 0, 2, 0, 0, 27, 0])
        let setup = try decoder.decode(request, on: state)
        XCTAssertTrue(setup[0].detail.contains("GET_DESCRIPTOR Configuration"))
        let other = try decoder.decode(frame(descriptor, name: 3, reply: true), on: state)
        XCTAssertEqual(other.count, 1)
        let response = frame(descriptor, reply: true)
        let events = try decoder.decode(response, on: state)
        XCTAssertEqual(events.map(\.kind), [.complete, .review])
        XCTAssertEqual(events[0].source, "Bus 1 #4")
        XCTAssertTrue(events[0].detail.hasSuffix("Storage + Boot keyboard"))
        XCTAssertEqual(try decoder.decode(response, on: state).count, 1)
        for type: UInt8 in 0...3 {
            let secret = Array("secret-text".utf8)
            let records = try decoder.decode(frame(secret, reply: true, endpointType: type), on: state)
            XCTAssertEqual(records.count, 1)
            XCTAssertFalse(records[0].detail.contains("secret-text"))
        }
    }

    func testNetworkReviewRequiresAMatchingDescriptor() throws {
        let configuration: [UInt8] = [9, 2, 18, 0, 1, 1, 0, 128, 50, 9, 4, 0, 0, 1, 2, 6, 0, 0]
        let reply = frame(configuration, reply: true)
        XCTAssertEqual(try decoder.decode(reply, on: state).map(\.kind), [.complete])
        _ = try decoder.decode(frame([128, 6, 0, 2, 0, 0, 18, 0]), on: state)
        let records = try decoder.decode(reply, on: state)
        XCTAssertEqual(records.map(\.kind), [.complete, .review])
        XCTAssertTrue(records.last?.detail.contains("Network interface") == true)
        let setAddress = try decoder.decode(frame([0, 5, 11, 0, 0, 0, 0, 0]), on: state)
        XCTAssertTrue(setAddress[0].detail.hasSuffix("SET_ADDRESS 11"))
        let getStatus = try decoder.decode(frame([128, 0, 0, 0, 0, 0, 2, 0]), on: state)
        XCTAssertTrue(getStatus[0].detail.hasSuffix("GET_STATUS"))
    }

    func testPacketTimingIsBoundToThePipeAndConsumedOnce() throws {
        let first = Event.Record(number: 42, timestampMicros: 100, capturedBytes: 40, originalBytes: 40)
        let last = Event.Record(number: 45, timestampMicros: 147, capturedBytes: 42, originalBytes: 44)
        var submit = frame([], endpointType: 2)
        submit[4] = 64
        let request = try decoder.decode(submit, on: state, record: first)[0]
        XCTAssertEqual(request.transfer?.endpointAddress, 0x82)
        XCTAssertEqual(request.transfer?.speed, "super")
        XCTAssertEqual(request.record?.number, 42)
        var other = submit
        other[30] = 2
        _ = try decoder.decode(other, on: state, record: last)
        let reply = frame([0, 0], reply: true, endpointType: 2)
        let event = try decoder.decode(reply, on: state, record: last)[0]
        XCTAssertEqual(event.transfer?.submittedRecord, 42)
        XCTAssertEqual(event.transfer?.requestedBytes, 64)
        XCTAssertEqual(event.transfer?.bytes, 2)
        XCTAssertEqual(event.transfer?.elapsedMicroseconds, 47)
        XCTAssertTrue(event.detail.contains("truncated 42/44 B"))
        XCTAssertTrue(event.detail.contains("#42 +47 µs"))
        XCTAssertNil(try decoder.decode(reply, on: state, record: last)[0].transfer?.submittedRecord)
        other[3] = 1
        other[8] = 3
        let failure = try decoder.decode(other, on: state, record: first)[0]
        XCTAssertEqual(failure.kind, .error)
        XCTAssertEqual(failure.transfer?.submittedRecord, 45)
        XCTAssertNil(failure.transfer?.elapsedMicroseconds)
    }

    func testSetupFieldsAndRedaction() throws {
        let standard = frame([128, 6, 0, 1, 0, 0, 18, 0])
        let event = try decoder.decode(standard, on: state)[0]
        let setup = try XCTUnwrap(event.transfer?.setup)
        XCTAssertEqual(setup.fields, "bm=80 req=06 val=0100 idx=0000 len=18")
        for code: UInt8 in [0x21, 0x40, 0xc0, 0xe0] {
            let other = frame([code, 7, 0x34, 0x12, 0x78, 0x56, 0x10, 1])
            let row = try decoder.decode(other, on: state)[0]
            let fields = try XCTUnwrap(row.transfer?.setup)
            XCTAssertEqual(fields.wLength, 272)
            XCTAssertNil(fields.wValue)
            XCTAssertNil(fields.wIndex)
            let json = try XCTUnwrap(String(data: JSONEncoder().encode(row), encoding: .utf8))
            XCTAssertFalse(json.contains("wIndex"))
            XCTAssertFalse(json.contains("wValue"))
            XCTAssertFalse(json.contains("4660"))
        }
        var iso = frame([], reply: true, endpointType: 1)
        iso[12] = 8
        XCTAssertEqual(try decoder.decode(iso, on: state)[0].transfer?.isoFrames, 8)
    }

    func testTruncationAndBadHeaders() throws {
        let packet = frame([128, 6, 0, 1, 0, 0, 18, 0])
        for end in 0..<packet.count {
            XCTAssertThrowsError(try decoder.decode(Array(packet.prefix(end)), on: state))
        }
        for (offset, value): (Int, UInt8) in [(1, 2), (2, 31), (2, 255), (3, 2), (29, 128), (30, 32), (31, 4)] {
            var invalid = packet
            invalid[offset] = value
            XCTAssertThrowsError(try decoder.decode(invalid, on: state))
        }
        for length: UInt8 in [0, 1, 255] {
            _ = try decoder.decode(frame([128, 6, 0, 2, 0, 0, 18, 0]), on: state)
            let malformed = frame([9, 2, 18, 0, 1, 1, 0, 128, 50, length, 4, 0, 0, 1, 3, 1, 1, 0], reply: true)
            XCTAssertEqual(try decoder.decode(malformed, on: state).map(\.kind), [.complete])
        }
    }

    func testLiveViewGroupsOnlySuccessfulDataCompletions() throws {
        decoder.summarize = true
        let bytes = [UInt8](repeating: 1, count: 16)
        for _ in 0..<3 {
            XCTAssertTrue(try decoder.decode(frame(bytes, endpointType: 2), on: state).isEmpty)
            XCTAssertTrue(try decoder.decode(frame(bytes, reply: true, endpointType: 2), on: state).isEmpty)
        }
        let failed = frame([], reply: true, endpointType: 2, status: 5)
        XCTAssertEqual(try decoder.decode(failed, on: state)[0].kind, .error)
        let setup = frame([0, 9, 1, 0, 0, 0, 0, 0])
        XCTAssertEqual(try decoder.decode(setup, on: state)[0].kind, .request)
        let totals = decoder.flush()
        XCTAssertEqual(totals.count, 1)
        XCTAssertEqual(totals[0].detail, "BULK IN ep2 · 3 transfers · 48 B")
        XCTAssertEqual(totals[0].transfer?.bytes, 48)
        XCTAssertEqual(totals[0].transfer?.count, 3)
        XCTAssertTrue(decoder.flush().isEmpty)
    }

    func testFailedCompletionDoesNotReportInterfaces() throws {
        _ = try decoder.decode(frame([128, 6, 0, 2, 0, 0, 18, 0]), on: state)
        let failed = frame([9, 2, 18, 0, 1, 1, 0, 128, 50, 9, 4, 0, 0, 1, 3, 1, 1, 0], reply: true, status: 5)
        let result = try decoder.decode(failed, on: state)
        XCTAssertEqual(result.map(\.kind), [.error])
        XCTAssertTrue(result.first?.detail.contains("0x00000005") == true)
    }

    func testClassicPcapAndWrongLinkType() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var pcap: [UInt8] = [
            0xd4, 0xc3, 0xb2, 0xa1, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            255, 255, 0, 0, 10, 1, 0, 0,
            1, 0, 0, 0, 0, 0, 0, 0, 32, 0, 0, 0, 32, 0, 0, 0
        ]
        pcap += frame([], reply: true, endpointType: 2, header: 32)
        try Data(pcap).write(to: file)
        let capture = try Capture(file: file.path)
        let count = try capture.drain(on: state) { event, date in
            XCTAssertEqual(event.kind, .complete)
            XCTAssertEqual(event.detail, "BULK IN ep2 · 0 B")
            XCTAssertEqual(event.record?.capturedBytes, 32)
            XCTAssertEqual(event.record?.originalBytes, 32)
            XCTAssertEqual(event.record?.timestampMicros, 1_000_000)
            XCTAssertEqual(date.timeIntervalSince1970, 1)
        }
        XCTAssertEqual(count, 1)
        try Data(pcap.dropLast()).write(to: file)
        let truncated = try Capture(file: file.path)
        XCTAssertThrowsError(try truncated.drain(on: state) { _, _ in })
        pcap[20...21] = [1, 0]
        try Data(pcap).write(to: file)
        XCTAssertThrowsError(try Capture(file: file.path))
    }
}
