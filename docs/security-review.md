# Security review · usbtrail v1.2.0

23 December 2026 · [Source](https://github.com/sbabicz-labs/usbtrail/commit/e8ab4fbf3f546a74586ac8ce958beb7ab17b5527) · [Release and SHA-256 manifest](https://github.com/sbabicz-labs/usbtrail/releases/tag/v1.2.0) · [CycloneDX SBOM](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.2.0/usbtrail.cdx.json)

This update adds a USB 2.0 packet reader, expands Darwin transfer decoding and queries endpoint properties. The review focused on untrusted capture files, accidental disclosure, live port selection and update notices.

## What changed

- **USB 2.0 packets.** [The decoder](../Sources/usbtrail/Packet.swift) checks the PID, length and applicable CRC before reporting a packet. It reads data in place to verify the CRC and omits both the data and checksum value. A bad packet yields an error row. Later records remain readable. A broken pcap container can stop the stream.
- **Host transfers.** [Request tracking](../Sources/usbtrail/Transfers.swift) matches operation, location, address, endpoint and type. At 4,096 pending submissions, the next submission clears the table. Missing, discarded or out-of-order records can leave completions without timing. The CLI shows local record numbers and omits opaque host operation IDs. Class and vendor requests omit `wValue` and `wIndex`.
- **Endpoint access.** The [IOKit helper](../Sources/CPCap/endpoints.h) queries cached endpoint properties for a selected device when it appears or changes. It issues no device requests and never opens, claims or seizes a USB interface. Endpoint rows indicate capabilities. Their absence does not establish inactivity.
- **Demo separation.** Saved port-only files remain valid. Demo output requires opt-in and a separate command. Every demo JSON event is marked synthetic. The program stores the setting only.
- **Version notices.** A newer stable tag can trigger an interactive notice. Machine output and offline version queries suppress it. The cache is never used for installation. The installer checks the release hash before replacing a file.

## Local evidence for v1.2.0

| Check | Observed result |
| --- | --- |
| Tests | 33 tests passed in debug, release, AddressSanitizer and ThreadSanitizer runs on Apple silicon. |
| Build | Apple-signed Xcode 27.1, Swift 6.4. The local arm64 compiler SHA-256 is `c90fc92073e78cd2b3c65efcacf65acfaf4290b02f7a9d301853563b85f4a993`. The [Namespace image](../.github/workflows/ci.yml) has a separate compiler pin. Both executable slices passed strict signature verification. |
| CLI | A connected accessory reported six unique endpoints on one port and none on the other two. Demo opt-in, saved port retention, notification suppression and rejection of an incorrect install checksum passed. |
| Record handling | Two [Wireshark traces](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers) yielded 476 host records and 238 matched completions. Four [Packetry captures](https://github.com/greatscottgadgets/packetry/tree/f63dc4a893e9f33649372229d36c8297e6c004d5/tests) yielded 16,303 packets. The bad-CRC and bad-cable files yielded 3 and 8 checksum errors respectively. The other two had none. Two generated streams exercised a further 12,000 records. |
| Static checks | Strict SwiftLint, Clang header checks, ShellCheck, actionlint with both Namespace labels, offline zizmor and Gitleaks passed. No third-party Swift packages were added. |
| Reproducibility | A clean checkout produced byte-identical universal binaries and CycloneDX 1.6 inventories. [GitHub release verification](https://cli.github.com/manual/gh_release_verify-asset) passed for all five assets. The binary SHA-256 is `bdf253d64d88aa78ff29b349f2307a487e0edde0dc57d3f16e6682b1ca46b81e`. |
| Inventory | The SBOM matches the release commit and executable. Grype 0.124.0 reported zero matches and zero exclusions using the 23 December database. The inventory covers 18 direct macOS dependencies. |
| Published release | The pinned installer passed in zsh and Bash. An interactive copy of v1.1.0 detected v1.2.0 from GitHub. The new build stayed quiet. An interrupted download left the previous executable intact. After a retry, the in-place update installed the exact published bytes, preserved port 2 and skipped a second installation. |

This Mac had no accessible XHC interface. Live packet delivery, a physical unplug during a watch and execution on an Intel Mac remain unverified. The packet tests used replay and standard input. The local checks incurred no Namespace runner usage. The earlier CodeQL run below predates the packet reader.

## Previous review · v1.1.0

23 December 2026 · [Reviewed build inputs](https://github.com/sbabicz-labs/usbtrail/commit/025e92140448d829b19738a39a4856d7dcb1abed) · [Binary SBOM](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail.cdx.json)

This review covered local USB observations, user-supplied captures, configuration, terminal and agent output, networking, updates and the release process. No critical or high-severity issue was confirmed. Two local scope errors in v1.0.0 have regression tests and fixes in v1.1.0.

## Findings

### Medium · A broken configuration link could widen a watch

[Settings in v1.0.0](https://github.com/sbabicz-labs/usbtrail/blob/94884fe5d93a865a784a754441d62786c36f7a62/Sources/usbtrail/Options.swift#L70-L81) treated a missing link target like an absent preference. With a broken link in place of the settings file and no explicit port argument, the CLI watched every connector. This could include unrelated device metadata in local logs. It required a local configuration problem. A USB device alone could not change the file.

**Confirmed and fixed.** [Settings](https://github.com/sbabicz-labs/usbtrail/blob/7974f0384e466df1229ac9d444aedeb89d528c2f/Sources/usbtrail/Options.swift#L84) now reject symlinks, nonregular files, files over 4 KiB and unreadable data. The [regression test](https://github.com/sbabicz-labs/usbtrail/blob/7974f0384e466df1229ac9d444aedeb89d528c2f/Tests/USBTrailTests/SelectionTests.swift#L90) checks that a broken link cannot select all ports. A truly absent preference still defaults to all ports. Use an explicit `--port` for a sensitive session. [CWE-636](https://cwe.mitre.org/data/definitions/636.html) · OWASP A10:2025.

### Low · Shared activity could look specific to a port

[Port selection in v1.0.0](https://github.com/sbabicz-labs/usbtrail/blob/94884fe5d93a865a784a754441d62786c36f7a62/Sources/usbtrail/Selection.swift#L15) looked at known routes. A second device on the same bus with no known route could contribute to the first connector’s reported operation count. This affected attribution of a counter. The selected-port packet filter was separate.

**Confirmed in a simulated topology and fixed.** [The bus check](https://github.com/sbabicz-labs/usbtrail/blob/7974f0384e466df1229ac9d444aedeb89d528c2f/Sources/usbtrail/Model.swift#L199) now requires all observed devices on the bus to map to the same connector. Ambiguous totals stay at bus level and disappear from a [single-port watch](https://github.com/sbabicz-labs/usbtrail/blob/7974f0384e466df1229ac9d444aedeb89d528c2f/Tests/USBTrailTests/SelectionTests.swift#L25). [CWE-451](https://cwe.mitre.org/data/definitions/451.html) · OWASP A06:2025.

## Evidence

| Review | Result and scope |
| --- | --- |
| Swift tests | All 25 tests passed in debug and optimized builds and in separate AddressSanitizer and ThreadSanitizer runs on Apple silicon. [Namespace CI](https://github.com/sbabicz-labs/usbtrail/actions/runs/51431156449) passed on the same build inputs. |
| Static review | SwiftLint in strict mode, ShellCheck, actionlint and zizmor’s offline auditor checks passed. [CodeQL’s 28 Swift rules](https://github.com/sbabicz-labs/usbtrail/actions/runs/51430065525) reported no findings on `510a15b`, including the updater. The subsequent bus attribution and parser changes were reviewed and tested locally. |
| Credentials | Gitleaks scanned all reachable Git history. GitHub’s initial secret scan completed. No open secret scanning or Dependabot alerts were reported at review time. |
| USB handling | 476 records replayed from two public [Darwin USB traces](https://wiki.wireshark.org/SampleCaptures#usb-packets-with-darwin-macos-etc-headers). Synthetic tests cover truncated records, matching control replies, port filtering across hubs, terminal control characters and omitted payloads. |
| Update handling | A temporary build with an older version fetched the published release and installed the exact verified bytes. Tests reject altered data, ambiguous assets, incorrect tags, unsafe destinations and unsigned replacements. Checks alone left the binary unchanged. |
| Supply chain | No external SwiftPM packages. The [v1.0.0 inventory](sbom/usbtrail-v1.0.0.cdx.json) covers 13 direct macOS dependencies. The v1.1.0 inventory covers 18, including update support. Both passed [CycloneDX 1.6](https://cyclonedx.org/docs/1.6/json/) validation. Grype 0.124.0 reported zero matches using its 23 December database. |

The inventories describe the application and direct load commands on both architectures. The macOS linker values are ABI metadata. The actual libraries and their patches come from the host. Package scanners cannot establish that those system libraries are free of vulnerabilities. Keep the Mac updated.

## Trust and limitations

- A product name, vendor ID or declared device class is a claim from the accessory. An agent must treat these strings as data. USB approval and authentication warnings reflect explicit OS reports. A quiet watch cannot prove an accessory is trustworthy.
- The Mac exposed three USB-C ports. A post-release check with a physical accessory confirmed detection on the selected connector, an interface warning and no device rows on either other port. The Mac exposed no XHC capture interface. Live packet capture, plug and unplug transitions during a watch, and Intel execution still need testing. Both CPU slices passed static signature checks.
- The [installer](../README.md#install-the-verified-release) pins the release SHA-256 directly. Obtain the command from a trusted copy. The [updater](../Sources/usbtrail/Updates.swift) trusts macOS HTTPS validation, GitHub repository ID `1509111497`, the exact project path, immutable releases and the account authorized to publish them. Only a newer stable version can replace the executable.
- Automated notices fetch public release metadata. No USB observations go into the request. The cached version is used only for notices. To keep ordinary monitoring offline, set `USBTRAIL_NO_UPDATE_CHECK=1`.
- The update path cross-checks the tag’s commit and both SHA-256 sources. Both are hosted by GitHub. A compromised publisher could still issue a new release. The ad hoc signature checks file integrity and the expected identifier. It cannot prove publisher identity or Apple notarization. You can independently check [GitHub’s release attestation](https://cli.github.com/manual/gh_release_verify-asset) with `gh release verify-asset v1.2.0 "$HOME/.local/bin/usbtrail" -R sbabicz-labs/usbtrail`.

## Reproduce the local checks

From a clean release checkout on macOS, run the following commands. SBOM validation needs the [CycloneDX CLI](https://github.com/CycloneDX/cyclonedx-cli) on your path. CI checks its SHA-256 before using it.

```sh
swift test -Xswiftc -warnings-as-errors
swift test -c release
swift test --sanitize=address
swift test --sanitize=thread
scripts/build-macos.sh
python3 scripts/sbom.py v1.2.0 > .build/dist/usbtrail.cdx.json
cyclonedx validate --input-format json --input-version v1_6 --input-file .build/dist/usbtrail.cdx.json --fail-on-errors
```
