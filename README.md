# usbtrail

See what happens when you plug a USB-C accessory into a Mac. Run `usbtrail`, connect a device and follow the timeline in Terminal. The tool works locally and uses the I/O Registry and the system copy of libpcap. It never takes over an accessory or writes a capture.

## Get started

Requires macOS 13 or later and the Xcode command line tools to build. There are no third-party packages.

```sh
swift build -c release
.build/release/usbtrail demo
.build/release/usbtrail
```

Try `usbtrail list` for one snapshot. Press **Ctrl-C** to stop the live view. With packet capture available, `usbtrail` groups data completions by endpoint every half second. Use `usbtrail --all` to see individual transfers, including submissions.

## What the lines mean

| Event | Evidence |
| --- | --- |
| `PORT` / `PLUG` / `LINK` / `UNPLUG` | Physical USB-C state, active transports, approval and power information when published by macOS. A charger may have no USB data function. |
| `DEVICE` / `ATTACH` / `CHANGE` / `DETACH` | Device name, vendor and product IDs, connection speed and functions. `#4` is a temporary USB address. |
| `I/O` | Controller operation counts or USB disk driver bytes since the last sample. These counters can include background activity. |
| `SUBMIT` / `DONE` | A host request or a controller completion with direction, endpoint and byte count. `IN` means toward the Mac. |
| `REVIEW` | Check whether you expected a keyboard or network interface. The same label calls out a transport flagged as unauthorized or an explicit authentication failure. |
| `ERROR` | A transfer returned a nonzero status or a capture source became unavailable. |

**A review is a prompt to check the accessory.** Many legitimate docks expose several interfaces. A reported name or vendor ID does not prove identity. No warning does not establish that an accessory is safe.

## USB transfers

The live view automatically uses accessible XHC interfaces with the Darwin USB link type. Many Macs expose none. In that case you still get port, device and available activity updates. Keep system protections enabled.

To inspect a Darwin USB trace from your own hardware, use `usbtrail read session.pcapng`. Classic pcap and standard input (`usbtrail read -`) also work. These records describe transfers between the host and controller. A hardware analyzer is needed for electrical signaling and raw USB-C Power Delivery messages.

## Feedback

[Open an issue](https://github.com/sbabicz-labs/usbtrail/issues/new/choose) to report a problem or suggest a change. Please leave out captures, private device names and serial numbers. Pull requests and patches are closed.
