import Darwin
import Foundation

let usage = """
usbtrail \(Release.installed)  ·  USB-C activity on your Mac

  usbtrail [watch] [--port N|all] [--seconds N] [--packets | --summary]
  usbtrail list [--connected] [--port N]
  usbtrail config [--port N|all] [--demo on|off]
  usbtrail read FILE
  usbtrail demo                 (disabled until config --demo on)
  usbtrail version              (also --version)
  usbtrail update [--check]

Run list to find physical USB-C numbers. --connected hides idle ports.
Watch follows your saved port. --port overrides it for this run only.
Use config --port 2 to save a default or config --port all to reset.
Watch shows individual records by default. --summary groups data by endpoint.
--all aliases --packets. --seconds stops the watch automatically.
read accepts Darwin USB or USB 2.0 analyzer pcap/pcapng (- for stdin).
config --demo off disables synthetic output. No demo data is saved.

update --check reports the newest release. update verifies and installs it.
Interactive list and watch check GitHub daily. Set USBTRAIL_NO_UPDATE_CHECK=1 to skip.
Use --json for machine-readable results. Watches and replays emit one event per line.
Press Ctrl-C to stop. Without XHC, only ports, device details and counters are live.
"""

var jsonOutput = false

func writeJSON(_ value: some Encodable) {
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(value)
        guard let line = String(data: encoded, encoding: .utf8) else { throw Failure("Invalid UTF-8") }
        print(line)
    } catch {
        fputs("usbtrail: JSON encoding failed\n", stderr)
        exit(1)
    }
}

let terminal = isatty(STDOUT_FILENO) == 1
let color = terminal && getenv("NO_COLOR") == nil && ProcessInfo.processInfo.environment["TERM"] != "dumb"
let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()

func style(_ text: String, _ code: String) -> String {
    color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
}

func title(_ mode: String, _ detail: String) {
    guard !jsonOutput else { return }
    let name = style("usbtrail " + Release.installed, "1;36")
    print("\(name)  /  \(style(mode, "1"))    \(detail)")
}

func display(_ event: Event, _ time: Date) {
    if jsonOutput {
        var row = event
        row.timestamp = row.record.map { Double($0.timestampMicros) / 1_000_000 } ?? time.timeIntervalSince1970
        writeJSON(row)
        return
    }
    let tint: String
    switch event.kind {
    case .plug, .attach, .complete: tint = "1;32"
    case .unplug, .detach: tint = "35"
    case .review: tint = "1;33"
    case .error: tint = "1;31"
    case .activity, .info: tint = "90"
    default: tint = "36"
    }
    let micros = event.record?.timestampMicros ?? Int64(time.timeIntervalSince1970 * 1_000_000)
    let seconds = Date(timeIntervalSince1970: Double(micros / 1_000_000))
    let fraction = event.record == nil ? String(format: ".%03d", Int(micros / 1000 % 1000))
                                       : String(format: ".%06d", Int(micros % 1_000_000))
    let stamp = clock.string(from: seconds) + fraction
    let tag = style(event.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0), tint)
    let source = event.source + String(repeating: " ", count: max(0, 12 - event.source.count))
    let prefix = "\(style(stamp, "90"))  \(tag)  \(style(source, "1"))"
    let number = event.record.map { "\($0.interface ?? "")#\($0.number) " } ?? ""
    let setup = event.transfer?.setup.map { " · " + $0.fields } ?? ""
    let detail = number + event.detail + setup
    let column = stamp.count + source.count + 14
    print(prefix + layout(detail, column: column))
}

func layout(_ detail: String, column: Int) -> String {
    var window = winsize()
    guard terminal, ioctl(STDOUT_FILENO, TIOCGWINSZ, &window) == 0, window.ws_col > 0,
          column + detail.count > Int(window.ws_col) else { return "  " + detail }
    var line = ""
    var result = ""
    for field in detail.components(separatedBy: " · ") {
        if !line.isEmpty && line.count + field.count + 5 > Int(window.ws_col) {
            result += "\n  " + line
            line = ""
        }
        line += (line.isEmpty ? "" : " · ") + field
    }
    return result + "\n  " + line
}

func show(_ event: Event) { display(event, Date()) }

func replay(_ file: String) throws {
    let capture = try Capture(file: file)
    let format = capture.isAnalyzer ? "USB 2.0 packets" : "Darwin USB transfers"
    title("REPLAY", format + " · capture time (local)")
    var records = 0
    let state = Snapshot()
    while true {
        let count = try autoreleasepool { try capture.drain(on: state, emit: display) }
        guard count > 0 else { break }
        records += count
    }
    guard records > 0 else { throw Failure("Capture contains no USB records") }
    if !jsonOutput { print("\(records) USB records") }
}

func present(_ state: Snapshot, options: Options, port: Int?) {
    let once = options.command == .list
    let initial = state.changes(from: nil, endpoints: endpoints)
    if once && jsonOutput {
        writeJSON(initial)
        return
    }
    let scope = port.map { " · USB-C \($0)" } ?? ""
    let hint = once ? "Local USB registry" : "Connect a USB-C device · Ctrl-C to stop"
    title((once ? "SNAPSHOT" : "LIVE") + scope, hint)
    initial.forEach(show)
    if options.connected && initial.isEmpty {
        show(Event(.info, "Ports", "No connected USB-C ports detected", port: port))
    } else {
        if state.ports.isEmpty && !options.connected {
            show(Event(.info, "Ports", "No USB-C port state exposed · using USB bus IDs", port: port))
        }
        if state.devices.isEmpty {
            show(Event(.info, "Devices", "No external USB devices detected", port: port))
        }
    }
}

func connectInterfaces(_ captures: inout [String: Capture], state: Snapshot, port: Int?, individual: Bool) {
    if let port, state.rootPorts.isEmpty {
        show(Event(.info, "Packets", "No USB route for this port · showing connector events only", port: port))
        return
    }
    do {
        for name in try Capture.interfaces() where captures[name] == nil {
            do {
                let capture = try Capture(interface: name, summarize: !individual)
                if port != nil { try capture.restrictToPorts(Set(state.rootPorts.keys)) }
                captures[name] = capture
                let mode = individual ? "Individual USB transfers" : "Grouped data · --packets shows records"
                show(Event(.info, name, mode, port: port))
            } catch {
                show(Event(.error, name, "\(error)", port: port))
            }
        }
    } catch {
        show(Event(.error, "Capture", "\(error)", port: port))
    }
}

func drain(_ captures: inout [String: Capture], on state: Snapshot, port: Int?) -> Bool {
    var busy = false
    for (name, capture) in captures {
        do {
            if try capture.drain(on: state, emit: display) == 256 { busy = true }
        } catch {
            captures[name] = nil
            show(Event(.error, name, "Capture stopped · \(error)", port: port))
        }
    }
    return busy
}

func monitor(_ options: Options, port: Int?) throws {
    var state = try Snapshot.current().selecting(port: port, connected: options.connected)
    present(state, options: options, port: port)
    guard options.command == .watch else { return }
    var captures = [String: Capture]()
    connectInterfaces(&captures, state: state, port: port, individual: options.individual)
    if captures.isEmpty && (port == nil || !state.rootPorts.isEmpty) {
        show(Event(.info, "Packets", "XHC unavailable · no live packets · use usbtrail read FILE", port: port))
    }
    let start = ProcessInfo.processInfo.systemUptime
    let end = options.seconds.map { start + Double($0) } ?? .infinity
    var next = start + 0.5
    while true {
        let now = ProcessInfo.processInfo.systemUptime
        try autoreleasepool {
            if now >= next || now >= end {
                for (name, capture) in captures { capture.flush(interface: name).forEach(show) }
                let current = try Snapshot.current().selecting(port: port)
                let events = current.changes(from: state, endpoints: endpoints)
                events.forEach(show)
                let remap = port != nil && state.rootPorts != current.rootPorts
                if remap { captures.removeAll() }
                state = current
                if now < end && (remap || events.contains(where: { $0.kind == .plug || $0.kind == .attach })) {
                    connectInterfaces(&captures, state: state, port: port, individual: options.individual)
                }
                next = now + 0.5
            }
            guard now < end else { return }
            if !drain(&captures, on: state, port: port) {
                Thread.sleep(forTimeInterval: min(end - now, captures.isEmpty ? 0.5 : 0.03))
            }
        }
        if now >= end { break }
    }
}

@MainActor
func update(checkOnly: Bool) async throws {
    let release = try await Updates.latest()
    let newer = try Release.newer(release.tagName)
    let install = newer && !checkOnly
    if install { try await Updates.install(release) }
    if jsonOutput {
        struct Result: Encodable {
            let installed: String
            let latest: String
            let updateAvailable: Bool
            let updated: Bool
        }
        writeJSON(Result(installed: install ? release.tagName : Release.installed, latest: release.tagName,
                         updateAvailable: newer && !install, updated: install))
    } else if install {
        print("Updated usbtrail \(Release.installed) → \(release.tagName) · SHA-256 verified")
    } else if let message = Updates.notification(for: release.tagName) {
        print(message)
    } else {
        print("usbtrail \(Release.installed) · no newer release (latest \(release.tagName))")
    }
}

setlinebuf(stdout)
do {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    jsonOutput = options.json
    let settings = Settings()
    let notify = terminal && isatty(STDERR_FILENO) == 1 && !jsonOutput
        && getenv("USBTRAIL_NO_UPDATE_CHECK") == nil && getenv("CI") == nil
    let cache = URL.cachesDirectory.appendingPathComponent("io.github.sbabicz-labs.usbtrail/latest")
    switch options.command {
    case .watch:
        let port = try options.portSpecified ? options.port : settings.read().port
        if notify { Task.detached { await Updates.notice(cache: cache) } }
        try monitor(options, port: port)
    case .list:
        try monitor(options, port: options.port)
        if notify { await Updates.notice(cache: cache) }
    case .version:
        if jsonOutput { writeJSON(["version": Release.installed]) } else { print("usbtrail " + Release.installed) }
    case .update(let checkOnly):
        try await update(checkOnly: checkOnly)
    case .config:
        let saved = try settings.configure(options)
        let enabled = saved.demo == true
        if jsonOutput {
            print("{\"demo\":\(enabled),\"port\":\(saved.port.map(String.init) ?? "null")}")
        } else {
            title("CONFIG", "Default watch · " + (saved.port.map { "USB-C \($0)" } ?? "all ports"))
            print("Synthetic demo · " + (enabled ? "on" : "off"))
            print(clean(settings.url.path))
        }
    case .demo:
        guard try settings.read().demo == true else {
            throw Failure("Demo is disabled. Enable synthetic output with usbtrail config --demo on")
        }
        title("DEMO", "Synthetic USB-C session · no hardware access")
        try demo { event in
            if terminal && !jsonOutput { Thread.sleep(forTimeInterval: 0.35) }
            var row = event
            row.synthetic = true
            show(row)
        }
    case .read(let path): try replay(path)
    case .help: print(usage)
    }
} catch {
    fputs("usbtrail: \(error)\n", stderr)
    exit(1)
}
