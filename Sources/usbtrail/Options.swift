import Foundation

struct Options {
    enum Command: Equatable {
        case watch, list, config, read(String), demo, help, version, update(checkOnly: Bool)

        init(_ words: [String]) throws {
            switch words {
            case [], ["watch"]: self = .watch
            case ["list"]: self = .list
            case ["config"]: self = .config
            case ["demo"]: self = .demo
            case ["--version"], ["version"]: self = .version
            case ["update", "--check"]: self = .update(checkOnly: true)
            case ["update"]: self = .update(checkOnly: false)
            case ["--help"], ["-h"]: self = .help
            case _ where words.count == 2 && words[0] == "read": self = .read(words[1])
            default: throw Failure("Unknown command or option. Try usbtrail --help")
            }
        }
    }

    private(set) var command: Command = .watch
    var port: Int?
    var portSpecified = false
    var connected = false
    var demo: Bool?
    private var packets: Bool?
    var individual: Bool { packets ?? true }
    var json = false
    var seconds: Int?

    init(_ args: [String]) throws {
        var remaining = args[...]
        var words = [String]()
        while let arg = remaining.popFirst() {
            if arg == "--json" { json = true } else if try !consume(arg, remaining: &remaining) { words.append(arg) }
        }
        command = try Command(words)
        try validate()
    }

    private mutating func consume(_ arg: String, remaining: inout ArraySlice<String>) throws -> Bool {
        switch arg {
        case "--port":
            guard !portSpecified, let value = remaining.popFirst() else {
                throw Failure("Use --port once with a USB-C number or all")
            }
            portSpecified = true
            port = try Self.parsePort(value)
        case "--seconds":
            guard seconds == nil, let value = remaining.popFirst(), let duration = Int(value), duration > 0 else {
                throw Failure("--seconds needs a positive whole number")
            }
            seconds = duration
        case "--connected": connected = true
        case "--all", "--packets", "--summary":
            guard packets == nil else { throw Failure("Choose either --packets or --summary") }
            packets = arg != "--summary"
        case "--demo":
            guard demo == nil, let value = remaining.popFirst(), ["on", "off"].contains(value) else {
                throw Failure("Use config --demo on or config --demo off")
            }
            demo = value == "on"
        default: return false
        }
        return true
    }

    private static func parsePort(_ value: String) throws -> Int? {
        if value == "all" { return nil }
        guard let number = Int(value), number > 0 else { throw Failure("Use --port NUMBER or --port all") }
        return number
    }

    private func validate() throws {
        guard !connected || command == .list else { throw Failure("Use --connected with list") }
        guard demo == nil || command == .config else { throw Failure("Use --demo with config") }
        guard command == .watch || seconds == nil else { throw Failure("Use --seconds with watch") }
        if packets != nil && command != .watch {
            guard case .read = command, individual else { throw Failure("Use --packets or --summary with watch") }
        }
        guard !portSpecified || [.list, .watch, .config].contains(command) else {
            throw Failure("--port selects a physical connector on this Mac for watch, list or config")
        }
    }
}

struct Settings {
    struct Values: Codable, Equatable {
        var port: Int?
        var demo: Bool?
    }

    let url: URL

    init(directory: URL? = nil) {
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        let root = directory ?? xdg.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil } ?? home
        url = root.appendingPathComponent("usbtrail/config.json")
    }

    func read() throws -> Values {
        do {
            guard let data = try smallFile(url) else { return Values() }
            guard let raw = try JSONSerialization.jsonObject(with: data) as? Properties,
                  raw.keys.allSatisfy({ $0 == "port" || $0 == "demo" }),
                  !raw.values.contains(where: { $0 is NSNull }) else { throw Failure("Invalid setting") }
            let values = try JSONDecoder().decode(Values.self, from: data)
            guard (values.port ?? 1) > 0 else { throw Failure("Invalid port") }
            return values
        } catch {
            throw Failure("Cannot read usbtrail/config.json. Use a regular file with {\"port\":2,\"demo\":false} or {}")
        }
    }

    func save(_ values: Values) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: url, options: .atomic)
    }

    func configure(_ options: Options) throws -> Values {
        var saved = try read()
        if options.portSpecified { saved.port = options.port }
        if let demo = options.demo { saved.demo = demo }
        if options.portSpecified || options.demo != nil { try save(saved) }
        return saved
    }
}

// Only absence means "no preference". A broken link must never widen the watch.
func smallFile(_ url: URL) throws -> Data? {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if descriptor == -1 && errno == ENOENT { return nil }
    guard descriptor >= 0 else { throw Failure("Cannot open local file") }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4096,
          let data = try file.read(upToCount: 4097), data.count == info.st_size else {
        throw Failure("Expected a regular file up to 4 KiB")
    }
    return data
}
