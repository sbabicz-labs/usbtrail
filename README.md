# usbtrail

Watch a USB-C accessory connect to your Mac. See the port, device ID, speed and functions it exposes. A **REVIEW** line calls attention to things you may want to check, such as a storage device that can also type.

**Live USB transfers depend on macOS exposing an accessible XHC interface.** If you see `XHC unavailable`, the port and device watch still works. You can also replay a USB capture.

## Video walkthrough

[![Terminal walkthrough listing three connectors, watching USB-C 2, reviewing a simulated drive with keyboard input and replaying USB storage transfers](docs/usbtrail.gif)](docs/usbtrail.mp4)

[Download the 29-second MP4](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.0.0/usbtrail.mp4) or follow the commands below. The keyboard warning comes from the synthetic demo. The last one uses the SanDisk SSD trace from [Wireshark’s USB capture samples](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers).

## Run it on a Mac

The [v1.0.0 release](https://github.com/sbabicz-labs/usbtrail/releases/tag/v1.0.0) contains one executable for Apple silicon and Intel, targeting macOS 13 or later. It is ad hoc signed and has no Apple notarization. To build locally, see [Build from source](#build-from-source).

In an empty directory, download the executable, verify its SHA-256 and try a simulated session.

```sh
curl -fL https://github.com/sbabicz-labs/usbtrail/releases/download/v1.0.0/usbtrail -o usbtrail &&
printf '%s  usbtrail\n' '4bc729a64320c72240c21945b9dfc812e9d38f92c77e6658c032c6b97a6476f1' | shasum -a 256 -c - &&
chmod u+x usbtrail &&
./usbtrail demo
```

With GitHub CLI installed, you can also verify the release attestation using `gh release verify-asset v1.0.0 ./usbtrail -R sbabicz-labs/usbtrail`.

Now find the port number, start the watch and plug in your accessory. Replace `2` with the connector you want. Press **Ctrl-C** to stop.

```sh
./usbtrail list
./usbtrail watch --port 2
```

## Choose a connector

| Command | What it does |
| --- | --- |
| `./usbtrail list` | Lists all known USB-C ports, including idle ones, and current USB devices. |
| `./usbtrail list --connected` | Hides idle ports. An attached charger may have no USB data device. |
| `./usbtrail list --port 2` | Inspects one connector and the devices behind its hub. |
| `./usbtrail config --port 2` | Saves USB-C 2 for future watches. Run `./usbtrail config` to see the setting and file. |
| `./usbtrail` | Watches the saved connector, or all connectors by default. |
| `./usbtrail --port 3 --seconds 15` | Watches a different port for 15 seconds without changing the saved choice. |
| `./usbtrail --port all` | Watches every port for this session. Use `./usbtrail config --port all` to clear the saved selection. |
| `./usbtrail --port 2 --all` | Shows individual USB transfers on port 2 where capture is available. |
| `./usbtrail read ssd.pcapng` | Replays a [Darwin USB](https://www.tcpdump.org/linktypes/LINKTYPE_USB_DARWIN.html) pcap or pcapng, link type 266. Use `-` for standard input. |

The configuration file is `~/.config/usbtrail/config.json`, or `$XDG_CONFIG_HOME/usbtrail/config.json` when that directory is set to an absolute path. Use `{"port":2}` for USB-C 2 and `{}` for every connector. Only the live watch loads this default. A damaged file or unavailable selection stops that watch. `list` remains available for discovery.

A physical connector can have separate USB 2 and USB 3 routes. usbtrail uses the routes macOS reports to filter devices and their hub descendants. For a selected port, it applies the filter in libpcap before decoding. Unmapped devices and shared controller totals are excluded. Without a route, it shows only available connector events. A saved trace has its own bus numbering, so `read` rejects `--port`.

## Use with an agent

Open the `usbtrail` folder in Codex on the Mac you want to inspect. The [`$usbtrail` skill](.agents/skills/usbtrail/SKILL.md) is already in the [repository skill directory](https://learn.chatgpt.com/docs/build-skills). No global installation is needed. Other agents can start with [AGENTS.md](AGENTS.md).

For a fresh checkout, these commands pin the CLI and skill to the [v1.0.0 source](https://github.com/sbabicz-labs/usbtrail/commit/94884fe5d93a865a784a754441d62786c36f7a62). The agent can build it with the Xcode command line tools.

```sh
git clone --no-checkout https://github.com/sbabicz-labs/usbtrail.git &&
cd usbtrail &&
git checkout --detach 94884fe5d93a865a784a754441d62786c36f7a62
```

Try either prompt.

> Use $usbtrail to list connected ports. Explain unexpected device functions.

> Use $usbtrail to watch USB-C 2 for 15 seconds. Tell me what changed and whether any transfers were visible. Leave my settings alone.

For direct use, add `--json`. The commands below require no interactive input.

```sh
./usbtrail list --connected --json
./usbtrail watch --port 2 --seconds 10 --json
./usbtrail demo --json
```

- `list` returns a JSON array. An empty connected list is `[]`. A `PORT` row includes the physical `port` and `link.connected`. Look for `device.functions` on device rows.
- `config --json` returns an object. A `null` port means all connectors.
- Watch, demo and replay emit one JSON object per line. Each event has `kind`, `source`, `detail` and a Unix `timestamp` in seconds. Transfer rows include direction, endpoint, status, bytes and count under `transfer`. Fields without evidence are omitted.
- Check stderr and the exit code for command errors. Check `INFO` and `ERROR` events for coverage gaps during a watch. Use `--all` to see individual records. The default groups completed data transfers by endpoint every half second.
- Piped text is color-free. Set `NO_COLOR=1` to turn off color in Terminal.

## What the lines mean

| Event | Evidence |
| --- | --- |
| `PORT` / `PLUG` / `LINK` / `UNPLUG` | Physical USB-C state, active transports, approval and power information when published by macOS. A charger may have no USB data function. |
| `DEVICE` / `ATTACH` / `CHANGE` / `DETACH` | Device name, vendor and product IDs, connection speed and functions. `#4` is a temporary USB address. |
| `I/O` | Controller operation counts or USB disk driver bytes since the last sample. These counters can include background activity. |
| `SUBMIT` / `DONE` | A host request or a controller completion with direction, endpoint and byte count. `IN` means toward the Mac. |
| `REVIEW` | Check whether you expected a keyboard or network interface. The same label calls out a transport flagged as unauthorized or an explicit authentication failure. |
| `ERROR` | A transfer failed, records were dropped or a capture source became unavailable. |

**A review is a prompt to check the accessory.** Many legitimate docks expose several interfaces. A reported name or vendor ID does not prove identity. Treat unfamiliar devices cautiously even if no warning appears.

## What macOS exposes

The [I/O Registry](https://developer.apple.com/documentation/iokit/1514494-ioservicegetmatchingservices) supplies a snapshot about twice a second. A port may report a physical connection before a USB data device appears. `CC` means the USB-C configuration channel. If the Mac reports a power limit, it is the maximum for the selected power option. Actual draw can vary.

Port mapping depends on the Mac. `Bus 1 #4` identifies a bus and temporary device address when a connector number is unavailable. Activity counts cover the controller or disk driver and may include background work. Brief connections between samples can be missed. Where available, a change to the port connection counter is reported even if a device has already disappeared.

The system libpcap supplies host transfer records. `IN` goes toward the Mac and `OUT` toward the device. The byte count is requested on `SUBMIT` and completed on `DONE`. The CLI matches control requests to descriptor replies to recognize [USB interface classes](https://www.usb.org/defined-class-codes). It does not measure electrical signals or decode raw USB Power Delivery traffic. Keep macOS security protections enabled.

**Privacy.** Use only your own devices and traces. With no port selected, live capture covers the accessible USB controllers on the Mac. usbtrail never opens a device for control, sends traffic, saves a capture or uploads data. It omits transfer contents and serial number descriptors from output. Product names are device-provided and can still be identifying. Treat traces and terminal output as private.

## Build from source

Use the Xcode command line tools in a checkout of this repo. There are no third-party packages.

```sh
swift test
swift build -c release
.build/release/usbtrail demo
.build/release/usbtrail
```

Run [`scripts/build-macos.sh`](scripts/build-macos.sh) from the repository root for the universal distribution build at `.build/dist/usbtrail`. The script compiles both CPU architectures, signs locally and prints the SHA-256.

[CI](.github/workflows/ci.yml) runs on the [smallest native macOS Namespace runner](https://namespace.so/docs/reference/github-actions/runner-configuration), with 6 vCPUs and 14 GB of memory. It fetches the exact push SHA and checks the Apple signature and SHA-256 of the Swift compiler before testing and building both architectures. No third-party actions run. Release tags are protected against updates and deletion, and release assets are immutable.

## Feedback

[Open an issue](https://github.com/sbabicz-labs/usbtrail/issues/new/choose) to report a problem or suggest a change. Please leave out captures, private device names and serial numbers. Pull requests and patches are closed.
