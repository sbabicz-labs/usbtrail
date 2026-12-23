import Darwin
import Foundation

let usage = """
usbtrail  ·  USB-C activity on your Mac

  usbtrail              Watch ports, devices and available USB transfers
  usbtrail --all        Show each transfer instead of grouping data by endpoint
  usbtrail list         Show current ports and devices once
  usbtrail read FILE    Replay a Darwin USB pcap or pcapng file (- for stdin)
  usbtrail demo         Try a synthetic device session without hardware
  usbtrail --help       Show this help

Plug in a device while watching. Press Ctrl-C to stop.
No XHC capture interface? Port events and available controller counters still work.
"""

let terminal = isatty(STDOUT_FILENO) == 1
let color = terminal && getenv("NO_COLOR") == nil && ProcessInfo.processInfo.environment["TERM"] != "dumb"
let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
}()

func style(_ text: String, _ code: String) -> String {
    color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
}

func title(_ mode: String, _ detail: String) {
    print("\(style("usbtrail", "1;36"))  /  \(style(mode, "1"))    \(detail)")
}

func display(_ event: Event, _ time: Date) {
    let tint: String
    switch event.kind {
    case .plug, .attach, .complete: tint = "1;32"
    case .unplug, .detach: tint = "35"
    case .review: tint = "1;33"
    case .error: tint = "1;31"
    case .activity, .info: tint = "90"
    default: tint = "36"
    }
    let stamp = style(clock.string(from: time), "90")
    let tag = style(event.kind.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0), tint)
    let source = event.source + String(repeating: " ", count: max(0, 12 - event.source.count))
    var window = winsize()
    let wrap = terminal && ioctl(STDOUT_FILENO, TIOCGWINSZ, &window) == 0 && window.ws_col > 0
        && 25 + source.count + event.detail.count > Int(window.ws_col)
    let gap = wrap ? "\n  " : "  "
    print("\(stamp)  \(tag)  \(style(source, "1"))\(gap)\(event.detail)")
}

func show(_ event: Event) { display(event, Date()) }

func replay(_ file: String) throws {
    let capture = try Capture(file: file)
    title("REPLAY", "Darwin USB · capture time (local)")
    var records = 0
    let state = Snapshot()
    while true {
        let count = try autoreleasepool { try capture.drain(on: state, emit: display) }
        guard count > 0 else { break }
        records += count
    }
    guard records > 0 else { throw Failure("Capture contains no USB records") }
    print("\(records) USB records")
}

func monitor(once: Bool, all: Bool = false) throws {
    var state = try Snapshot.current()
    title(once ? "SNAPSHOT" : "LIVE", once ? "Local USB registry" : "Connect a USB-C accessory · Ctrl-C to stop")
    state.changes(from: nil).forEach(show)
    if state.ports.isEmpty {
        show(Event(.info, "Ports", "No USB-C port state exposed · using USB bus IDs"))
    }
    if state.devices.isEmpty {
        show(Event(.info, "Devices", "No external USB devices detected"))
    }
    guard !once else { return }

    var captures = [String: Capture]()
    func connectInterfaces() {
        do {
            for name in try Capture.interfaces() where captures[name] == nil {
                do {
                    captures[name] = try Capture(interface: name, summarize: !all)
                    let mode = all ? "Every transfer" : "Data grouped by endpoint · use --all for every transfer"
                    show(Event(.info, name, mode))
                } catch {
                    show(Event(.error, name, "\(error)"))
                }
            }
        } catch {
            show(Event(.error, "Capture", "\(error)"))
        }
    }
    connectInterfaces()
    if captures.isEmpty {
        show(Event(.info, "Packets", "XHC unavailable · try usbtrail read FILE"))
    }
    var next = ProcessInfo.processInfo.systemUptime + 0.5
    while true {
        try autoreleasepool {
            if ProcessInfo.processInfo.systemUptime >= next {
                for (name, capture) in captures { capture.flush(interface: name).forEach(show) }
                let current = try Snapshot.current()
                let events = current.changes(from: state)
                events.forEach(show)
                if events.contains(where: { $0.kind == .plug || $0.kind == .attach }) { connectInterfaces() }
                state = current
                next = ProcessInfo.processInfo.systemUptime + 0.5
            }
            var busy = false
            for (name, capture) in captures {
                do {
                    if try capture.drain(on: state, emit: display) == 256 { busy = true }
                } catch {
                    captures[name] = nil
                    show(Event(.error, name, "Capture stopped · \(error)"))
                }
            }
            if !busy { Thread.sleep(forTimeInterval: captures.isEmpty ? 0.5 : 0.03) }
        }
    }
}

setlinebuf(stdout)
do {
    let args = Array(CommandLine.arguments.dropFirst())
    switch args {
    case []: try monitor(once: false)
    case ["--all"]: try monitor(once: false, all: true)
    case ["list"]: try monitor(once: true)
    case ["demo"]:
        title("DEMO", "Synthetic USB-C session · no hardware access")
        try demo { event in
            if terminal { Thread.sleep(forTimeInterval: 0.35) }
            show(event)
        }
    case ["--help"], ["-h"]: print(usage)
    case _ where args.count == 2 && args[0] == "read": try replay(args[1])
    default: throw Failure(usage)
    }
} catch {
    fputs("usbtrail: \(error)\n", stderr)
    exit(1)
}
