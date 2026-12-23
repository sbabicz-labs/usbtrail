# Security review · usbtrail v1.1.0

23 December 2026 · [Reviewed build inputs](https://github.com/sbabicz-labs/usbtrail/commit/025e92140448d829b19738a39a4856d7dcb1abed) · [Binary SBOM](https://github.com/sbabicz-labs/usbtrail/releases/download/v1.1.0/usbtrail.cdx.json)

This review covered local USB observations, user-supplied captures, configuration, terminal and agent output, networking, updates and the release process. No critical or high-severity issue was confirmed. Two local scope errors in v1.0.0 have regression tests and fixes in v1.1.0.

## Findings

### Medium · A broken configuration link could widen a watch

[Settings in v1.0.0](https://github.com/sbabicz-labs/usbtrail/blob/94884fe5d93a865a784a754441d62786c36f7a62/Sources/usbtrail/Options.swift#L70-L81) treated a missing link target like an absent preference. With a broken link in place of the settings file and no explicit port argument, the CLI watched every connector. This could include unrelated device metadata in local logs. It required a local configuration problem. A USB device alone could not change the file.

**Confirmed and fixed.** [Settings](../Sources/usbtrail/Options.swift#L84) now reject symlinks, nonregular files, files over 4 KiB and unreadable data. The [regression test](../Tests/USBTrailTests/SelectionTests.swift#L90) checks that a broken link cannot select all ports. A truly absent preference still defaults to all ports. Use an explicit `--port` for a sensitive session. [CWE-636](https://cwe.mitre.org/data/definitions/636.html) · OWASP A10:2025.

### Low · Shared activity could look specific to a port

[Port selection in v1.0.0](https://github.com/sbabicz-labs/usbtrail/blob/94884fe5d93a865a784a754441d62786c36f7a62/Sources/usbtrail/Selection.swift#L15) looked at known routes. A second device on the same bus with no known route could contribute to the first connector’s reported operation count. This affected attribution of a counter. The selected-port packet filter was separate.

**Confirmed in a simulated topology and fixed.** [The bus check](../Sources/usbtrail/Model.swift#L199) now requires all observed devices on the bus to map to the same connector. Ambiguous totals stay at bus level and disappear from a [single-port watch](../Tests/USBTrailTests/SelectionTests.swift#L25). [CWE-451](https://cwe.mitre.org/data/definitions/451.html) · OWASP A06:2025.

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
- The update path cross-checks the tag’s commit and both SHA-256 sources. Both are hosted by GitHub. A compromised publisher could still issue a new release. The ad hoc signature checks file integrity and the expected identifier. It cannot prove publisher identity or Apple notarization. You can independently check [GitHub’s release attestation](https://cli.github.com/manual/gh_release_verify-asset) with `gh release verify-asset v1.1.0 "$HOME/.local/bin/usbtrail" -R sbabicz-labs/usbtrail`.

## Reproduce the local checks

From a clean release checkout on macOS, run the following commands. SBOM validation needs the [CycloneDX CLI](https://github.com/CycloneDX/cyclonedx-cli) on your path. CI checks its SHA-256 before using it.

```sh
swift test -Xswiftc -warnings-as-errors
swift test -c release
swift test --sanitize=address
swift test --sanitize=thread
scripts/build-macos.sh
python3 scripts/sbom.py v1.1.0 > .build/dist/usbtrail.cdx.json
cyclonedx validate --input-format json --input-version v1_6 --input-file .build/dist/usbtrail.cdx.json --fail-on-errors
```
