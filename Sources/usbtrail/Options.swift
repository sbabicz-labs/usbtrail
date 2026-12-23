import Foundation

struct Options {
    enum Command: Equatable {
        case watch, list, config, read(String), demo, help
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
                if value != "all" {
                    guard let number = Int(value), number > 0 else { throw Failure("Use --port NUMBER or --port all") }
                    port = number
                }
            case "--seconds":
                guard seconds == nil, let value = remaining.popFirst(), let n = Int(value), n > 0 else {
                    throw Failure("--seconds needs a positive whole number")
                }
                seconds = n
            case "--connected": connected = true
            case "--all": individual = true
            case "--json": json = true
            default: words.append(arg)
            }
        }
        switch words {
        case [], ["watch"]: command = .watch
        case ["list"]: command = .list
        case ["config"]: command = .config
        case ["demo"]: command = .demo
        case ["--help"], ["-h"]: command = .help
        case _ where words.count == 2 && words[0] == "read": command = .read(words[1])
        default: throw Failure("Unknown command or option. Try usbtrail --help")
        }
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
            let values = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))
            if values.isEmpty { return nil }
            guard values.count == 1, let port = values["port"], port > 0 else { throw Failure("Invalid port") }
            return port
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw Failure("Cannot read usbtrail/config.json. Expected {\"port\":2} or {} for all ports")
        }
    }

    func save(_ port: Int?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(port.map { ["port": $0] } ?? [:])
        try data.write(to: url, options: .atomic)
    }
}
