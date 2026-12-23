import CPCap
import Foundation

final class Capture {
    private let handle: OpaquePointer
    private var decoder = Transfers()
    private var sequence: UInt64 = 0
    private var interfaceName: String?
    private var link = DLT_USB_DARWIN
    var isAnalyzer: Bool { link != DLT_USB_DARWIN }
    private static let limit = 4096

    static func interfaces() throws -> [String] {
        var head: UnsafeMutablePointer<pcap_if_t>?
        var error = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
        guard pcap_findalldevs(&head, &error) == 0 else { throw Failure(clean(String(cString: error))) }
        defer { if let head { pcap_freealldevs(head) } }
        var names = [String]()
        var current = head
        while let entry = current?.pointee {
            let name = String(cString: entry.name)
            if name.hasPrefix("XHC"), name.count > 3, name.dropFirst(3).allSatisfy(\.isNumber) {
                names.append(name)
            }
            current = entry.next
        }
        return names.sorted()
    }

    init(file: String) throws {
        var error = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
        guard let capture = pcap_open_offline(file, &error) else { throw Failure(clean(String(cString: error))) }
        link = pcap_datalink(capture)
        guard [DLT_USB_DARWIN, DLT_USB_2_0, 293, 294, 295].contains(link) else {
            pcap_close(capture)
            throw Failure("Expected Darwin USB (266) or USB 2.0 analyzer packets (288, 293–295)")
        }
        handle = capture
    }

    private var dropped: UInt32 = 0

    func flush(interface: String) -> [Event] {
        var events = decoder.flush()
        var stats = pcap_stat()
        if pcap_stats(handle, &stats) == 0, stats.ps_drop != dropped {
            dropped = stats.ps_drop
            events.append(Event(.error, interface, "Capture incomplete · \(dropped) records dropped so far"))
        }
        return events
    }

    init(interface: String, summarize: Bool) throws {
        decoder.summarize = summarize
        interfaceName = interface
        var error = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
        guard let capture = pcap_open_live(interface, Int32(Self.limit), 0, 50, &error) else {
            throw Failure(clean(String(cString: error)))
        }
        guard pcap_datalink(capture) == DLT_USB_DARWIN else {
            pcap_close(capture)
            throw Failure("Interface does not provide Darwin USB transfers")
        }
        guard pcap_setnonblock(capture, 1, &error) == 0 else {
            pcap_close(capture)
            throw Failure(clean(String(cString: error)))
        }
        handle = capture
    }

    func restrictToPorts(_ roots: Set<UInt32>) throws {
        guard !isAnalyzer, !roots.isEmpty else { throw Failure("Cannot capture without a USB-C route") }
        // locationID is little endian. Match the bus and first hub tier, including downstream devices.
        let expression = roots.sorted().map {
            "(link[27] = \($0 >> 24) and (link[26] & 240) = \(($0 >> 16) & 240))"
        }.joined(separator: " or ")
        var filter = bpf_program()
        guard pcap_compile(handle, &filter, expression, 1, PCAP_NETMASK_UNKNOWN) == 0 else {
            throw Failure("Cannot compile the USB-C filter")
        }
        defer { pcap_freecode(&filter) }
        guard pcap_setfilter(handle, &filter) == 0 else { throw Failure("Cannot apply the USB-C filter") }
    }

    deinit { pcap_close(handle) }

    // Finite batches keep a busy storage device from starving hotplug updates.
    func drain(on state: Snapshot, emit: (Event, Date) -> Void) throws -> Int {
        var count = 0
        while count < 256 {
            var header: UnsafeMutablePointer<pcap_pkthdr>?
            var data: UnsafePointer<UInt8>?
            let status = pcap_next_ex(handle, &header, &data)
            if status == 0 || status == PCAP_ERROR_BREAK { return count }
            guard status == 1, let meta = header?.pointee, let data else {
                throw Failure(clean(String(cString: pcap_geterr(handle))))
            }
            guard meta.caplen <= meta.len, (0...253_402_300_799).contains(meta.ts.tv_sec),
                  (0..<1_000_000).contains(meta.ts.tv_usec) else { throw Failure("Invalid pcap record") }
            sequence += 1
            count += 1
            let micros = Int64(meta.ts.tv_sec) * 1_000_000 + Int64(meta.ts.tv_usec)
            let record = Event.Record(number: sequence, timestampMicros: micros, capturedBytes: meta.caplen,
                                      originalBytes: meta.len, interface: interfaceName)
            let date = Date(timeIntervalSince1970: Double(micros) / 1_000_000)
            if isAnalyzer {
                let packet = UnsafeBufferPointer(start: data, count: Int(meta.caplen))
                emit(Packet.decode(packet, link: link, record: record), date)
                continue
            }
            var size = min(Int(meta.caplen), Self.limit)
            // Bulk, interrupt and isochronous data need only the transport header.
            if size >= 32, data[31] != 0 { size = min(size, max(32, Int(data[2]))) }
            let bytes = Array(UnsafeBufferPointer(start: data, count: size))
            for event in try decoder.decode(bytes, on: state, record: record) { emit(event, date) }
        }
        return count
    }
}
