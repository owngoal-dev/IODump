# IODump

![IODump Banner](Documents/Site/banner.png)

**IODump** exports sanitized Apple `IODeviceTree` (`.iotd`) archives from real iOS devices (iOS 15.0 and later) for hardware and firmware analysis.

[简体中文](README_zh-Hans.md)

## Why `.iotd`?

An IPSW's static `DeviceTree` is only a template with placeholders that iBoot populates at boot time from hardware fuses and board detection. **IODump** reads the live `IODeviceTree` from a real device, strips all per-device private values, audits every removed field, and exports a standard UTF-8 XML Property List (`.iotd`) directly compatible with `ioreg -a -l -p IODeviceTree` tooling.

Each exported file is named automatically with its device and build identifier, for example:

```
iPhone15,2_D73AP_18.6.2_22G100.iotd
```

## Privacy Redaction

Before any archive leaves the device, **IODump** runs a two-stage sanitizer and displays the full list of removed entries in **Privacy Audit**:

1. **Rule-based stripping**
   - Entire `/options` (NVRAM) property set (Find My tokens, boot volumes, user preferences, nonces)
   - Device and hardware serial numbers (`serial-number`, `IOPlatformSerialNumber`, `mlb-serial-number`, component serials)
   - Unique hardware identifiers (`unique-chip-id` / `ECID`, `die-id`, `IOPlatformUUID`, `unique-device-id-string`, `boot-uuid`, `apfs-preboot-uuid`, `boot-objects-path`)
   - Network MAC addresses (`mac-address-*`, `local-mac-address`, `bt-address`, `wifi-address`)
   - Cellular identifiers (`imei`, `meid`, `iccid`, `baseband-*`)
   - Nonces, seeds, entropy, tickets, and raw syscfg payloads (`random-seed`, `cl4-entropy`, `boot-nonce`, `ap-nonce`, `sep-nonce`, `BNCH`, `snon`, `syscfg-v2-data`, `boot-args`)
2. **Defense-in-depth fingerprint scan**
   - Captures concrete byte and ASCII fingerprints of the device's own serials, UUIDs, ECID, and MAC addresses in memory before Stage 1, then scans every remaining property value to scrub hidden copies inside vendor blobs.

Raw private data is never written to disk. When running with the root daemon (`iodumpd`), the sanitized archive is written to an immediately unlinked `0600` file descriptor handed back over XPC.

## Installation

One binary serves all distribution formats; the backend is resolved at runtime:

| Package | Target Environment | Notes |
| --- | --- | --- |
| `wiki.qaq.iodump_<ver>_iphoneos-arm64e.deb` | RootHide custom firmware | Install via your preferred package manager. Includes `IODump.app`, on-demand root `iodumpd`, and `/usr/bin/iodump`. |
| `wiki.qaq.iodump_<ver>_iphoneos-arm64.deb` | Rootless custom firmware (`/var/jb`) | Install via your preferred package manager. Includes `IODump.app`, on-demand root `iodumpd`, and `/var/jb/usr/bin/iodump`. |
| `IODump_<ver>.tipa` | TrollStore | Unsandboxed app bundle without daemon; captures directly in-process. |
| `IODump_<ver>.ipa` | Standard sideloading | Carries zero private entitlements; sign with your own certificate. Some sandbox-restricted properties may be omitted by iOS. |

## CLI Usage

On devices with the `.deb` package installed:

```sh
iodump dump                         # Export sanitized .iotd in current directory
iodump dump -o out.iotd --audit     # Write to out.iotd and print redacted fields
iodump inspect out.iotd             # Show metadata and hardware node coverage
iodump verify out.iotd              # Verify XML format and zero sensitive keys
```

## Building from Source

```sh
make harness     # Run IODumpKit unit tests on macOS
make check       # Run checklist, floor, accessibility, symbol, and invariant gates
make packages    # Build and verify roothide .deb, rootless .deb, .tipa, and .ipa
```

## License

MIT License — see [LICENSE](LICENSE).
