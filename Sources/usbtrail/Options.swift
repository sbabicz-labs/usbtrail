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
            case ["--version"]: self = .version
            case ["update", "--check"]: self = .update(checkOnly: true)
            case ["update"]: self = .update(checkOnly: false)
            case ["--help"], ["-h"]: self = .help
            case _ where words.count == 2 && words[0] == "read": self = .read(words[1])
            default: throw Failure("Unknown command or option. Try usbtrail --help")
            }
        }
    }

    let command: Command
    var port: Int?
    var portSpecified = false
    var connected = false
    var individual = false
    var json = false
    var seconds: Int?

    init(_ args: [String]) throws {
        var remaining = args[...]
        var words = [String]()
        while let arg = remaining.popFirst() {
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
            case "--all": individual = true
            case "--json": json = true
            default: words.append(arg)
            }
        }
        command = try Command(words)
        try validate()
    }

    private static func parsePort(_ value: String) throws -> Int? {
        if value == "all" { return nil }
        guard let number = Int(value), number > 0 else { throw Failure("Use --port NUMBER or --port all") }
        return number
    }

    private func validate() throws {
        guard !connected || command == .list else { throw Failure("Use --connected with list") }
        guard command == .watch || (!individual && seconds == nil) else {
            throw Failure("--all and --seconds are for the live watch")
        }
        guard !portSpecified || [.list, .watch, .config].contains(command) else {
            throw Failure("--port selects a physical connector on this Mac for watch, list or config")
        }
    }
}

struct Settings {
    let url: URL

    init(directory: URL? = nil) {
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        let root = directory ?? xdg.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil } ?? home
        url = root.appendingPathComponent("usbtrail/config.json")
    }

    func read() throws -> Int? {
        do {
            guard let data = try smallFile(url) else { return nil }
            let values = try JSONDecoder().decode([String: Int].self, from: data)
            if values.isEmpty { return nil }
            guard values.count == 1, let port = values["port"], port > 0 else { throw Failure("Invalid port") }
            return port
        } catch {
            throw Failure("Cannot read usbtrail/config.json. Use a regular file with {\"port\":2} or {} for all ports")
        }
    }

    func save(_ port: Int?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(port.map { ["port": $0] } ?? [:])
        try data.write(to: url, options: .atomic)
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
