# usbtrail

Watch a USB-C accessory connect to your Mac. See the port, device ID, speed and functions it exposes. A **REVIEW** line calls attention to things you may want to check, such as a storage device that can also type.

**Live USB transfers depend on macOS exposing an accessible XHC interface.** If you see `XHC unavailable`, the port and device watch still works. You can also replay a USB capture.

## Video walkthrough

[![Terminal walkthrough showing three USB-C ports, a simulated drive with keyboard input, and a replay of USB storage transfers](docs/usbtrail.gif)](docs/usbtrail.mp4)

[Download the 24-second MP4](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.0.0/usbtrail.mp4) or follow the commands below. The middle example is synthetic. The last one uses the SanDisk SSD trace from [Wireshark’s USB capture samples](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers).

## Run it on a Mac

The [v1.0.0 release](https://github.com/sbabicz-labs/usbtrail/releases/tag/v1.0.0) contains one executable for Apple silicon and Intel, targeting macOS 13 or later. It is ad hoc signed and has no Apple notarization. To build locally, see [Build from source](#build-from-source).

In an empty directory, download the executable, verify its SHA-256 and try a simulated session.

```sh
curl -fL https://github.com/sbabicz-labs/usbtrail/releases/download/v1.0.0/usbtrail -o usbtrail &&
printf '%s  usbtrail\n' 'e0a04065f4e3b2fa8133dc1388d063b2ff2c2371f8e83273cdba827ff0d77783' | shasum -a 256 -c - &&
chmod u+x usbtrail &&
./usbtrail demo
```

Now start the live watch, plug in a device and press **Ctrl-C** when finished.

```sh
./usbtrail
```

| Command | Use it to |
| --- | --- |
| `./usbtrail list` | Inspect current ports and devices once. |
| `./usbtrail` | Watch for changes. When capture is available, see control requests immediately and data totals by endpoint every half second. |
| `./usbtrail --all` | Print individual submissions and completions, including high-volume data transfers. |
| `./usbtrail read ssd.pcapng` | Replay a [Darwin USB](https://www.tcpdump.org/linktypes/LINKTYPE_USB_DARWIN.html) pcap or pcapng file, link type 266. Use `-` for standard input. |
| `./usbtrail demo` | Run the device and packet decoders on synthetic events without accessing hardware. |

Output is plain text in a pipe. Set `NO_COLOR=1` to turn off color in Terminal.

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

**Privacy.** Use only your own devices and traces. Live capture covers the accessible USB controllers on the Mac. usbtrail never opens a device for control, sends traffic, saves a capture or uploads data. It omits transfer contents and serial number descriptors from output. Product names are device-provided and can still be identifying. Treat traces and terminal output as private.

## Build from source

Use the Xcode command line tools in a checkout of this repo. There are no third-party packages.

```sh
swift test
swift build -c release
.build/release/usbtrail demo
.build/release/usbtrail
```

[CI](.github/workflows/ci.yml) runs on the [smallest native macOS Namespace runner](https://namespace.so/docs/reference/github-actions/runner-configuration), with 6 vCPUs and 14 GB of memory. It fetches the exact push SHA and checks the Apple signature and SHA-256 of the Swift compiler before testing and building both architectures. No third-party actions run. Release tags are protected against updates and deletion, and release assets are immutable.

## Feedback

[Open an issue](https://github.com/sbabicz-labs/usbtrail/issues/new/choose) to report a problem or suggest a change. Please leave out captures, private device names and serial numbers. Pull requests and patches are closed.
