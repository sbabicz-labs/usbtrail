# usbtrail

Watch a USB-C accessory connect to your Mac. See the port, device ID, speed and functions it exposes. A **REVIEW** line calls attention to things you may want to check, such as a storage device that can also type.

[![Terminal walkthrough listing three connectors, watching USB-C 2, reviewing a simulated drive with keyboard input and replaying USB storage transfers](docs/usbtrail.gif)](docs/usbtrail.mp4)

[Download the 29-second MP4](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail.mp4) or follow the commands below. The keyboard warning comes from the synthetic demo. The last one uses the SanDisk SSD trace from [Wireshark’s USB capture samples](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers).

## Install the verified release

[Download the macOS binary](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail) · [SHA256SUMS](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/SHA256SUMS) · [SBOM](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail.cdx.json) · [Release notes](https://github.com/sbabicz-labs/usbtrail/releases/tag/v1.1.0)

**macOS 13+ · Apple silicon and Intel.** Paste this block into Terminal to install v1.1.0. It downloads from the official GitHub release, checks the pinned SHA-256 and validates both code signatures before replacing `~/.local/bin/usbtrail`. No sudo or compiler is needed. Users of v1.0.0 should run this once to get the updater.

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
    'https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail' -o "$tmp"
  printf '%s  %s\n' 'd560c7ee6fb31381229ad301d85699df1a8f86af5ec7c09cc4dd82ca5c2246d5' "$tmp" | /usr/bin/shasum -a 256 -c -
  /usr/bin/codesign --verify --strict --all-architectures -R='identifier "io.github.sbabicz-labs.usbtrail"' "$tmp"
  /bin/chmod 755 "$tmp"
  /bin/mv -f "$tmp" usbtrail
  ./usbtrail --version
)
```

The binary is ad hoc signed with the hardened runtime enabled. Apple has not notarized it. You can also [build from source](#build-from-source). If your shell cannot find `usbtrail`, run `export PATH="$HOME/.local/bin:$PATH"` or use the full path.

## Find a port and watch

```sh
usbtrail demo
usbtrail list --connected
usbtrail list
usbtrail watch --port 2
```

The demo uses synthetic data. Replace `2` with the connector you want, plug in your accessory and press **Ctrl-C** to stop. **Live transfers require an accessible XHC interface.** If you see `XHC unavailable`, connector and device events still work. You can also replay a USB capture.

## Check for updates

```sh
usbtrail --version
usbtrail update --check
usbtrail update
```

Interactive `list` and `watch` check GitHub for a newer stable release. A successful check caches the version for 24 hours. The notice goes to stderr. Only `usbtrail update` installs anything. `update --check` always checks online and leaves the executable alone.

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
| `usbtrail --port 2 --all` | Shows individual USB transfers on port 2 where capture is available. |
| `usbtrail read ssd.pcapng` | Replays a [Darwin USB](https://www.tcpdump.org/linktypes/LINKTYPE_USB_DARWIN.html) pcap or pcapng, link type 266. Use `-` for standard input. |

The configuration file is `~/.config/usbtrail/config.json`, or `$XDG_CONFIG_HOME/usbtrail/config.json` when that directory is set to an absolute path. Use `{"port":2}` for USB-C 2 and `{}` for every connector. Only the live watch loads this default. A damaged file, a symbolic link in place of the settings file, a file larger than 4 KiB or an unavailable selection stops that watch. `list` remains available for discovery.

A physical connector can have separate USB 2 and USB 3 routes. usbtrail uses the routes macOS reports to filter devices and their hub descendants. For a selected port, it applies the filter in libpcap before decoding. Unmapped devices and shared controller totals are excluded. Without a route, it shows only available connector events. A saved trace has its own bus numbering, so `read` rejects `--port`.

## Use with an agent

Open the `usbtrail` folder in Codex on the Mac you want to inspect. The [`$usbtrail` skill](.agents/skills/usbtrail/SKILL.md) is already in the [repository skill directory](https://learn.chatgpt.com/docs/build-skills). No global installation is needed. Other agents can start with [AGENTS.md](AGENTS.md).

Install the verified binary above or let the agent build it locally with the Xcode command line tools. An agent should run `usbtrail update --check --json` when you request a version check. It should only install a release when you explicitly request the update.

To pin both the CLI source and the skill to [v1.1.0](https://github.com/sbabicz-labs/usbtrail/commit/7974f0384e466df1229ac9d444aedeb89d528c2f), run this in the parent directory before opening Codex.

```sh
git clone --no-checkout https://github.com/sbabicz-labs/usbtrail.git &&
cd usbtrail &&
git checkout --detach 7974f0384e466df1229ac9d444aedeb89d528c2f
```

Try either prompt.

> Use $usbtrail to list connected ports. Explain unexpected device functions.

> Use $usbtrail to watch USB-C 2 for 15 seconds. Tell me what changed and whether any transfers were visible. Leave my settings alone.

For direct use, add `--json`. The commands below require no interactive input.

```sh
usbtrail list --connected --json
usbtrail watch --port 2 --seconds 10 --json
usbtrail demo --json
```

- `list` returns a JSON array. An empty connected list is `[]`. A `PORT` row includes the physical `port` and `link.connected`. Look for `device.functions` on device rows.
- `config --json` returns an object. A `null` port means all connectors.
- `--version --json` returns the installed version offline. `update --check --json` returns `installed`, `latest`, `updateAvailable` and `updated` after a fresh GitHub check.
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

**Privacy.** Use only your own devices and traces. With no port selected, live capture covers the accessible USB controllers on the Mac. usbtrail never sends USB commands to devices, saves a capture or uploads USB data. The [version check](#check-for-updates) contacts GitHub, which sees the normal network request including your IP address. It omits transfer contents and serial number descriptors from output. Product names are device-provided and can still be identifying. Treat traces and terminal output as private.

## Build from source

Use the Xcode command line tools in a checkout of this repo. There are no third-party packages.

```sh
swift test
swift build -c release
.build/release/usbtrail demo
.build/release/usbtrail
```

Run [`scripts/build-macos.sh`](scripts/build-macos.sh) from the repository root for the universal distribution build at `.build/dist/usbtrail`. The script compiles both CPU architectures, signs locally and prints the SHA-256.

Generate the CycloneDX inventory from a clean checkout after running the distribution build.

```sh
python3 scripts/sbom.py v1.1.0 > .build/dist/usbtrail.cdx.json
```

[Review the checks and limits](docs/security-review.md) or verify GitHub’s attestation for the downloaded release binary with `gh release verify-asset v1.1.0 "$HOME/.local/bin/usbtrail" -R sbabicz-labs/usbtrail`.

[CI](.github/workflows/ci.yml) runs on the [smallest native macOS Namespace runner](https://namespace.so/docs/reference/github-actions/runner-configuration), with 6 vCPUs and 14 GB of memory. It fetches the exact push SHA and checks the Apple signature and SHA-256 of the Swift compiler before testing and building both architectures. CI also validates the binary’s SBOM with a hash-pinned CycloneDX CLI. A [manual CodeQL workflow](.github/workflows/security.yml) uses a pinned scanner and an Apple-verified compiler on macOS 26. No third-party actions run. Release tags are protected against updates and deletion, and release assets are immutable.

## Feedback

[Open an issue](https://github.com/sbabicz-labs/usbtrail/issues/new/choose) to report a problem or suggest a change. Please leave out captures, private device names and serial numbers. Pull requests and patches are closed.
