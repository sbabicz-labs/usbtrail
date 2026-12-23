import Foundation

// USB 2.0 chapter 8. Only tokens carry device and endpoint addresses.
struct Packet: Equatable, Encodable {
    let pid: String
    var address: UInt8?
    var endpoint: UInt8?
    var frame: UInt16?
    var dataBytes: Int?
    var hub: UInt8?
    var hubPort: UInt8?
    var crcValid: Bool?

    static func decode(_ bytes: UnsafeBufferPointer<UInt8>, link: Int32, record: Event.Record) -> Event {
        let source = [293: "USB low", 294: "USB full", 295: "USB high"][Int(link)] ?? "USB 2.0"
        func failure(_ message: String) -> Event {
            var event = Event(.error, source, message)
            event.record = record
            return event
        }
        guard record.capturedBytes == record.originalBytes else { return failure("Truncated USB packet") }
        guard let byte = bytes.first, byte >> 4 == (~byte & 15) else { return failure("Invalid USB PID") }
        let names = ["EXT", "OUT", "ACK", "DATA0", "PING", "SOF", "NYET", "DATA2",
                     "SPLIT", "IN", "NAK", "DATA1", "PRE/ERR", "SETUP", "STALL", "MDATA"]
        let pid = Int(byte & 15)
        var packet = Packet(pid: names[pid])
        var detail = packet.pid
        switch pid {
        case 0, 1, 4, 5, 8, 9, 13:
            let split = pid == 8
            guard bytes.count == (split ? 4 : 3) else { return failure("Invalid \(detail) token length") }
            packet.token(bytes, detail: &detail)
        case 3, 7, 11, 15:
            guard (3...1027).contains(bytes.count) else { return failure("Invalid \(detail) packet length") }
            packet.dataBytes = bytes.count - 3
            detail += " · \(bytes.count - 3) B"
            packet.crcValid = validData(bytes)
        default:
            guard bytes.count == 1 else { return failure("Invalid \(detail) packet length") }
        }
        if let valid = packet.crcValid { detail += valid ? " · CRC ok" : " · CRC failed" }
        var event = Event(packet.crcValid == false ? .error : .packet, source, detail)
        event.packet = packet
        event.record = record
        return event
    }

    private mutating func token(_ bytes: UnsafeBufferPointer<UInt8>, detail: inout String) {
        let split = pid == "SPLIT"
        var bits = UInt32(bytes[1]) | UInt32(bytes[2]) << 8
        if split { bits |= UInt32(bytes[3]) << 16 }
        if pid == "SOF" {
            frame = UInt16(bits & 0x7ff)
            detail += " · frame \(bits & 0x7ff)"
        } else if split {
            hub = bytes[1] & 127
            hubPort = bytes[2] & 127
            detail += bytes[1] & 128 == 0 ? " start" : " complete"
            detail += " · hub \(bytes[1] & 127) port \(bytes[2] & 127)"
        } else {
            address = bytes[1] & 127
            endpoint = UInt8((bits >> 7) & 15)
            detail += " · device \(bytes[1] & 127) ep\((bits >> 7) & 15)"
        }
        var crc: UInt32 = 31
        for _ in 0..<(split ? 19 : 11) {
            crc = (crc >> 1) ^ ((crc ^ bits) & 1 == 0 ? 0 : 0x14)
            bits >>= 1
        }
        crcValid = crc ^ 31 == bits
    }

    private static func validData(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        // Check the entire codeword in place. Never retain or print data or its CRC.
        var crc: UInt16 = 0xffff
        for byte in bytes.dropFirst() {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xa001) }
        }
        return crc == 0xb001
    }
}
