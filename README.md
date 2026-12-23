# usbtrail

Inspect USB-C devices on your Mac. Find the connector, see which endpoints it exposes, follow transfers and replay individual USB 2.0 packets. **REVIEW** flags capabilities worth checking, such as an unexpected keyboard.

[![USB-C walkthrough showing endpoint sizes, an input warning, a timed transfer, individual USB packets and the installed version](docs/usbtrail.gif)](docs/usbtrail.mp4)

[Watch the 30-second MP4](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/usbtrail.mp4). The first two views show selected output from a Mac. The replays use public [Wireshark](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers) and [Packetry](https://github.com/greatscottgadgets/packetry/tree/f63dc4a893e9f33649372229d36c8297e6c004d5/tests/hackrf-connect) captures.

## Install the verified release

[Download the macOS binary](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/usbtrail) · [SHA256SUMS](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/SHA256SUMS) · [SBOM](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/usbtrail.cdx.json) · [Release notes](https://github.com/sbabicz-labs/usbtrail/releases/tag/v1.2.0)

**macOS 13+ · Apple silicon and Intel.** Paste this block into Terminal to install v1.2.0. It downloads from the official GitHub release, checks the pinned SHA-256 and validates both code signatures before replacing `~/.local/bin/usbtrail`. No sudo or compiler is needed. Users of v1.0.0 should run this once to get the updater.

```sh
(
  set -eu
  mkdir -p "$HOME/.local/bin"
  cd "$HOME/.local/bin"
  test ! -d usbtrail && test ! -L usbtrail || exit 1
  tmp="$(/usr/bin/mktemp .usbtrail.XXXXXXXX)"
  trap '/bin/rm -f "$tmp"' EXIT
  /usr/bin/curl --disable --proto '=https' --proto-redir '=https' -fsSL \
    --connect-timeout 10 --max-time 90 --retry 3 --retry-connrefused \
    'https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/usbtrail' -o "$tmp"
  printf '%s  %s\n' 'bdf253d64d88aa78ff29b349f2307a487e0edde0dc57d3f16e6682b1ca46b81e' "$tmp" | /usr/bin/shasum -a 256 -c -
  /usr/bin/codesign --verify --strict --all-architectures -R='identifier "io.github.sbabicz-labs.usbtrail"' "$tmp"
  /bin/chmod 755 "$tmp"
  /bin/mv -f "$tmp" usbtrail
  ./usbtrail --version
)
```

The binary is ad hoc signed with the hardened runtime enabled. Apple has not notarized it. You can also [build from source](#build-from-source). If your shell cannot find `usbtrail`, run `export PATH="$HOME/.local/bin:$PATH"` or use the full path.

For an additional [GitHub attestation check](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/secure-your-dependencies/verify-release-integrity), use an authenticated GitHub CLI to verify the immutable release and the installed binary.

```sh
gh release verify v1.2.0 -R sbabicz-labs/usbtrail &&
gh release verify-asset v1.2.0 "$HOME/.local/bin/usbtrail" -R sbabicz-labs/usbtrail
```

## Find a port and watch

```sh
usbtrail list --connected
usbtrail watch --port 2 --packets
```

Use the USB-C number from `list`. Plug in the accessory and press **Ctrl-C** to stop. `ENDPOINT` rows show the device’s capabilities. For example, `0x82 BULK IN · max 64 B` means endpoint 2 can send packets of up to 64 bytes toward the Mac.

**Live transfers need an accessible XHC interface.** If the CLI says `XHC unavailable`, it can still show devices, endpoints, security warnings and available counters. It cannot see live USB packets on that Mac. Leave macOS protections enabled.

## Inspect packets

```sh
usbtrail read ssd.pcapng
usbtrail read analyzer.pcap --json
```

Use your own capture file, or pass `-` for a stream on standard input. The file determines the level of detail.

| Capture | What to look for |
| --- | --- |
| [Darwin USB](https://www.tcpdump.org/linktypes/LINKTYPE_USB_DARWIN.html) · 266 | The host submits a transfer, then the controller reports its result. `#32 BULK IN ep3 · 34 B · #29 +146 µs (268 B requested)` means record 32 completed request 29. One transfer can cover several packets. |
| [USB 2.0 analyzer](https://www.iana.org/assignments/pcap/pcap.xhtml) · 288, 293–295 | Each packet has its own row. Tokens carry addresses, data packets show lengths, and handshakes such as `ACK`, `NAK` and `STALL` report what happened. The CLI checks packet IDs and CRCs, then continues past damaged packets. |

**Try a real trace without hardware.** This downloads a [public Packetry capture](https://github.com/greatscottgadgets/packetry/blob/f63dc4a893e9f33649372229d36c8297e6c004d5/tests/hackrf-connect/capture.pcap) into a temporary file, verifies it, skips the repetitive start-of-frame lines and shows the first transactions.

```sh
(
  set -euo pipefail
  file="$(/usr/bin/mktemp -t usbtrail)"
  trap '/bin/rm -f "$file"' EXIT
  /usr/bin/curl --disable --proto '=https' --proto-redir '=https' -fsSL --max-time 60 --retry 3 --retry-connrefused \
    'https://raw.githubusercontent.com/greatscottgadgets/packetry/f63dc4a893e9f33649372229d36c8297e6c004d5/tests/hackrf-connect/capture.pcap' -o "$file"
  printf '%s  %s\n' '40c1f94dac9790b04ff81c4dc699cd1ed90084b8340ac803d116ab02ed75de1f' "$file" | /usr/bin/shasum -a 256 -c -
  usbtrail read "$file" | /usr/bin/awk '!/ SOF / && ++n <= 10'
)
```

Look for `#14 SETUP`, `#15 DATA0 · 8 B` and `#16 ACK`. These are three separate packets from the recording. A CRC checks for transmission errors. It cannot establish who made the device.

## Demo settings

Synthetic output is **off by default**. `usbtrail config --demo off` disables the demo without changing your saved port. No demo data is saved or mixed into a watch, list or recording. For a synthetic walkthrough, run `usbtrail config --demo on`, then `usbtrail demo`. Demo JSON rows carry `"synthetic":true`.

## Check for updates

The header and help show the installed version. `usbtrail version` and `usbtrail --version` work offline.

```sh
usbtrail version
usbtrail update --check
usbtrail update
```

Interactive `list` and `watch` automatically check GitHub for a newer stable release. A notice gives both versions and the command to update. A successful check caches the version for 24 hours. The notice goes to stderr. Only `usbtrail update` installs anything. `update --check` always checks online and leaves the executable alone.

Set `USBTRAIL_NO_UPDATE_CHECK=1` to suppress automatic checks. They also stay off in CI, JSON mode, pipes, replay, config and the demo. An explicit update command still contacts GitHub. No device information or capture contents are sent.

The updater checks the repository ID, release URL, immutable tag, source commit and SHA-256 from both the API and `SHA256SUMS`. It validates the staged binary and replaces the running copy atomically. Use your own installation directory. A check failure leaves the existing executable in place. If GitHub is unreachable, retry later. Never skip a checksum or signature error. See the [security review](docs/security-review.md) for the trust assumptions and limitations.

## Choose a connector

| Command | What it does |
| --- | --- |
| `usbtrail list` | Lists all known USB-C ports, including idle ones, and current USB devices. |
| `usbtrail list --connected` | Hides idle ports. An attached charger may have no USB data device. |
| `usbtrail list --port 2` | Inspects one connector and the devices behind its hub. |
| `usbtrail config --port 2` | Saves USB-C 2 for future watches. Run `usbtrail config` to see the setting and file. |
| `usbtrail` | Watches the saved connector, or all connectors by default. |
| `usbtrail --port 3 --seconds 15` | Watches a different port for 15 seconds without changing the saved choice. |
| `usbtrail --port all` | Watches every port for this session. Use `usbtrail config --port all` to clear the saved selection. |
| `usbtrail --port 2 --packets` | Shows each transfer on port 2. This is the default. `--all` remains an alias. |
| `usbtrail --port 2 --summary` | Groups successful data completions by endpoint every half second. Control transfers and failures remain visible. |
| `usbtrail read trace.pcap` | Reads a supported USB pcap or pcapng file. Use `-` for standard input. |

The configuration file is `~/.config/usbtrail/config.json`, or `$XDG_CONFIG_HOME/usbtrail/config.json` when that directory is set to an absolute path. `{"port":2,"demo":false}` selects USB-C 2 and disables the demo. Existing `{"port":2}` files still work. `{}` selects all ports and disables the demo. Only the live watch loads the saved connector. A damaged file, a symbolic link in place of the settings file, a file larger than 4 KiB or an unavailable selection stops that watch. `list` remains available for discovery.

A physical connector can have separate USB 2 and USB 3 routes. usbtrail uses the routes macOS reports to filter devices and their hub descendants. For a selected port, it applies the filter in libpcap before decoding. Unmapped devices and shared controller totals are excluded. Without a route, it shows only available connector events. A saved trace has its own bus numbering, so `read` rejects `--port`.

## Use with an agent

Open the `usbtrail` folder in Codex on the Mac you want to inspect. The [`$usbtrail` skill](.agents/skills/usbtrail/SKILL.md) is already in the [repository skill directory](https://learn.chatgpt.com/docs/build-skills). No global installation is needed. Other agents can start with [AGENTS.md](AGENTS.md).

Install the verified binary above or let the agent build it locally with the Xcode command line tools. An agent should run `usbtrail update --check --json` when you request a version check. It should only install a release when you explicitly request the update.

To pin the CLI source and agent skill to [v1.2.0](https://github.com/sbabicz-labs/usbtrail/commit/e8ab4fbf3f546a74586ac8ce958beb7ab17b5527), run this from the parent directory before opening Codex.

```sh
git clone --no-checkout https://github.com/sbabicz-labs/usbtrail.git &&
cd usbtrail &&
git checkout --detach e8ab4fbf3f546a74586ac8ce958beb7ab17b5527
```

Try either prompt.

> Use $usbtrail to list connected ports. Explain unexpected device functions.

> Use $usbtrail to watch USB-C 2 for 15 seconds. Tell me what changed and whether any transfers were visible. Leave my settings alone.

For direct use, add `--json`. The commands below require no interactive input.

```sh
usbtrail list --connected --json
usbtrail watch --port 2 --seconds 10 --json
usbtrail config --json
```

- `list` returns a JSON array. An empty connected list is `[]`. A `PORT` row includes the physical `port` and `link.connected`. Look for `device.functions` on device rows and `endpoint.address`, `direction`, `type`, `maxPacketBytes` and `interval` on `ENDPOINT` rows.
- `config --json` returns `port` and `demo`. A `null` port means all connectors.
- `--version --json` returns the installed version offline. `update --check --json` returns `installed`, `latest`, `updateAvailable` and `updated` after a fresh GitHub check.
- Watch, demo and replay emit one JSON object per line. Each event has `kind`, `source`, `detail` and a Unix `timestamp` in seconds. A captured `record` includes `number`, `timestampMicros`, `capturedBytes`, `originalBytes` and the live `interface` when applicable. Record numbers start at 1 for each source.
- `transfer` includes direction, endpoint, endpoint address, status, bytes and count. Matched replies add `submittedRecord`, `requestedBytes` and, when timestamps are ordered, `elapsedMicroseconds`. Control `setup` fields include `bmRequestType`, `bRequest` and `wLength`. Standard requests also include `wValue` and `wIndex`.
- `packet` contains the PID and the fields carried by that packet, such as `address`, `endpoint`, `dataBytes`, `frame` and `crcValid`. Absent fields are omitted.
- Check stderr and the exit code for command errors. Check `INFO` and `ERROR` events for coverage gaps during a watch. A malformed packet may be reported even if reading the file succeeds.
- Piped text is color-free. Set `NO_COLOR=1` to turn off color in Terminal.

## What the lines mean

| Event | Evidence |
| --- | --- |
| `PORT` / `PLUG` / `LINK` / `UNPLUG` | Physical USB-C state, active transports, approval and power information when published by macOS. A charger may have no USB data function. |
| `DEVICE` / `ATTACH` / `CHANGE` / `DETACH` | Device name, vendor and product IDs, connection speed and functions. `#4` is a temporary USB address. |
| `ENDPOINT` | The endpoint address, type, direction, maximum packet size and raw `bInterval` where available. IOKit may omit endpoints. These rows describe capabilities only. |
| `PACKET` | One USB analyzer packet. `SOF` carries a frame number. `DATA0` and `DATA1` report the data length without disclosing the data. |
| `I/O` | Controller operation counts or USB disk driver bytes since the last sample. These counters can include background activity. |
| `SUBMIT` / `DONE` | A host request or a controller completion with direction, endpoint and byte count. `IN` means toward the Mac. |
| `REVIEW` | Check whether you expected a keyboard or network interface. The same label calls out a transport flagged as unauthorized or an explicit authentication failure. |
| `ERROR` | A packet was malformed, a CRC check failed, a transfer failed, records were dropped or a capture source became unavailable. |

**A review is a prompt to check the accessory.** Many legitimate docks expose several interfaces. A reported name or vendor ID does not prove identity. Treat unfamiliar devices cautiously even if no warning appears.

## What macOS exposes

The [I/O Registry](https://developer.apple.com/documentation/iokit/1514494-ioservicegetmatchingservices) supplies a snapshot about twice a second. A port may report a physical connection before a USB data device appears. `CC` means the USB-C configuration channel. If the Mac reports a power limit, it is the maximum for the selected power option. Actual draw can vary.

Port mapping depends on the Mac. `Bus 1 #4` identifies a bus and temporary device address when a connector number is unavailable. Activity counts cover the controller or disk driver and may include background work. Brief connections between samples can be missed. Where available, a change to the port connection counter is reported even if a device has already disappeared.

The CLI reads endpoint properties for selected devices without opening or claiming their interfaces. System libpcap supplies host transfer records. `IN` goes toward the Mac and `OUT` toward the device. The byte count is requested on `SUBMIT` and completed on `DONE`. The CLI matches control requests to descriptor replies to recognize [USB interface classes](https://www.usb.org/defined-class-codes). It does not measure electrical signals or decode raw USB Power Delivery traffic. Keep macOS security protections enabled.

**Privacy.** Use only your own devices and traces. With no port selected, live capture covers the accessible USB controllers on the Mac. usbtrail never sends USB commands to devices, saves a capture or uploads USB data. The [version check](#check-for-updates) contacts GitHub, which sees the normal network request including your IP address. It omits transfer contents and serial number descriptors from output. Product names are device-provided and can still be identifying. Treat traces and terminal output as private.

## Build from source

Use the Xcode command line tools in a checkout of this repo. There are no third-party packages.

```sh
swift test
swift build -c release
.build/release/usbtrail version
.build/release/usbtrail list --connected
```

Run [`scripts/build-macos.sh`](scripts/build-macos.sh) from the repository root for the universal distribution build at `.build/dist/usbtrail`. The script compiles both CPU architectures, signs locally and prints the SHA-256.

Generate the CycloneDX inventory from a clean checkout after running the distribution build.

```sh
python3 scripts/sbom.py v1.2.0 > .build/dist/usbtrail.cdx.json
```

[Review the checks and limits](docs/security-review.md) or read the [immutable release procedure](RELEASE.md).

[CI](.github/workflows/ci.yml) requests the `nscloud-macos-goldengate-arm64-4x7` [Namespace macOS runner](https://namespace.so/docs/reference/github-actions/runner-configuration). It fetches the exact push SHA and checks the Apple signature and SHA-256 of the Swift compiler before testing and building both architectures. CI also validates the binary’s SBOM with a hash-pinned CycloneDX CLI. A [manual CodeQL workflow](.github/workflows/security.yml) uses a pinned scanner and an Apple-verified compiler on macOS 26. No third-party actions run. Release tags are protected against updates and deletion, and release assets are immutable.

## Feedback

Public issues and pull requests are closed. Keep captures, private device names and serial numbers private.

## License

[MIT](LICENSE)
