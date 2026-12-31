# IODump — Agent Notes

Export sanitized Apple `IODeviceTree` (`.iotd`) archives from real iOS devices on iOS 15.0+ — packaged for roothide (`iphoneos-arm64e`), rootless (`iphoneos-arm64`), TrollStore (`.tipa`), and ordinary sideloading (`.ipa`). **iOS only**: there is no Mac Catalyst build and no macOS app product (the local `Packages/IODumpKit` SwiftPM package runs host tests on macOS).

The single idea the design hangs off: **on-demand fd-returning root daemon with runtime fallback** — `iodumpd` launches on demand as root, captures and sanitizes `IODeviceTree` immediately into an unlinked `0600` temporary file descriptor handed back over XPC (keeping the 6 MB LaunchDaemon tiny and leaving zero raw sensitive data on disk), and exits after 3 seconds idle; when no daemon is present (TrollStore or ordinary sideload), the exact same binary falls back after a grace period to in-process capture and sanitization.

## Wire protocol (`Shared/Protocol/AppProtocol.swift`)

Closed list of two operations — never `exec(path, argv)`:

- `hello` — returns the canonical `installRoot` derived from `iodumpd`'s own `proc_pidpath`. The app resolves its backend at runtime as an enum (`.privileged(installRoot:)` vs `.inProcess`), never via a build flag.
- `dump` — `iodumpd` captures the live `IODeviceTree` via `CIOKitBridge`, runs two-stage `PrivacySanitizer` (path/key rules + defense-in-depth fingerprint scan), encodes an `ioreg`-compatible `.iotd` XML Property List, writes it to an unlinked `0600` temporary file, and returns that file descriptor (`archive_fd`) over XPC.

## Trust boundary (`IODumpd/PeerAuthenticator.swift`)

Before any request field is decoded, `iodumpd` verifies in order:
1. Kernel audit token (`xpc_connection_get_audit_token`)
2. `pid > 1`, `euid == 0 || euid == 501`
3. Peer entitlements: `wiki.qaq.iodump.client == true`, `com.apple.private.security.no-sandbox == true`, `platform-application == true` (matching `Packaging/IODump.entitlements` and `Packaging/IODumpCLI.entitlements`)
4. Canonical `proc_pidpath` (`realpath(3)`, NUL rejected): fast-path match against `<installRoot>/Applications/IODump.app/IODump` or `<installRoot>/usr/bin/iodump` (regular file, uid 0, owner-executable, not group/world writable); for `.app` clients only, generic container-mirror fallback requiring valid RFC 4122 UUID, root-owned non-writable entries, and whole-bundle streaming SHA-256 parity.

Nothing third-party links into `IODumpd`. `IODumpCLI` (`/usr/bin/iodump`) is the second authenticated peer and shares the exact runtime fallback logic.

## Hard rules

- **Checklist before code**: `CHECKLIST.md` is enforced by `Scripts/check-checklist.sh` on `make check`, `make harness`, and `make sim`.
- **Single binary across all wrappers**: no build flags distinguishing roothide, rootless, TrollStore, or sideload.
- **No install prefix in Swift**: `iodumpd` derives `installRoot` from `proc_pidpath`; `Shared/RoothideRoot.swift` is the only bootstrap inspection before `hello`.
- **App lifecycle**: `IODump/main.swift` resets saved scene state before `UIApplicationMain`; `ExecutableWatch` runs once early in `didFinishLaunching`; `QuietExit.run` is the only caller of `exit`.
- **Icons & UI**: `AppIcon.appiconset` ships three 1024x1024 JPEGs (Any, Dark, Tinted); in-app UI draws `AppIconMark` and never `UIImage(named: "AppIcon")`. Three or fewer top-level pages use a single navigation stack with a Settings bar button (no tab bar).
- **Accessibility & strings**: `check-accessibility.py`, `check-symbol-availability.py`, and `check-stale-strings.py` run on every `make check`. Every key in `IODump/Resources/Localizable.xcstrings` uses `extractionState: "manual"`.
- **Licenses**: `Scripts/collect-licenses.py` (scanned discipline) runs as the `Collect Licenses` build phase and writes `Licenses.json` into `IODump.app`; both `verify-deb.sh` and `verify-ipa.sh` require it.
- **Versions & floor**: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` live only in `Configuration/Version.xcconfig` (`BUILD_NUMBER` overridden on the `xcodebuild` command line in CI without dirtying the file); `IPHONEOS_DEPLOYMENT_TARGET = 15.0` lives only in `Configuration/Base.xcconfig`. `project.pbxproj` stays hand-written at `objectVersion = 77`.
- **No XPC Swift overlay macros**: all XPC constants go through `Shared/XPCShim` (`AppXPC`).
- **Sensitive-information read-through**: before every push, tag, or release, review the diff, staged payload, and built binaries (`strings`) for credentials, private paths, device identifiers, or hostnames.
- **No specific package manager named**: always say "your preferred package manager".

## Layout

- `Packages/IODumpKit/` — shared SwiftPM package (`CIOKitBridge` dynamic IOKit loader, `DeviceInfo`, `DeviceTreeCollector`, `PrivacySanitizer`, `IOTDArchive`, `DeviceTreeNode`, and macOS unit tests).
- `Shared/` — `AppProtocol`, `AppXPC`, `RoothideRoot`, and `XPCShim` C module.
- `IODump/` — UIKit iOS 15+ app (`main.swift`, `Application/`, `DaemonClient.swift`, `RootViewController.swift`, `RedactionAuditViewController.swift`, `TreeBrowserViewController.swift`, `SettingsViewController.swift`, `LicensesViewController.swift`, `Resources/`).
- `IODumpd/` — on-demand root LaunchDaemon (`main.swift`, `PeerAuthenticator.swift`, `System.swift`).
- `IODumpCLI/` — `iodump` command-line tool (`dump`, `inspect`, `verify`).
- `Configuration/` — `Base.xcconfig`, `Version.xcconfig`, `Development.xcconfig`, `Release.xcconfig`.
- `Packaging/` — entitlements, `wiki.qaq.iodumpd.plist`, `IODump-Info.plist`, `DEBIAN/` control and lifecycle hooks.
- `Scripts/` — build wrapper, deb/tipa/ipa packagers and verifiers, license collector, and floor/accessibility/symbol/invariant gates.
- `Documents/` — release notes (`Documents/Releases/`) and GitHub Pages site (`Documents/Site/`).

## Build & verify

- `make harness` — run `IODumpKit` tests on macOS.
- `make check` — checklist, project invariants, entitlements, launchd paths, SF Symbols, accessibility, stale strings.
- `make build` — check + harness + unsigned iPhoneOS build (`IODump.app`, `iodumpd`, `iodump`).
- `make sim` — Debug build for the iOS Simulator (exercises the in-process backend).
- `make packages` — build, floor-audit, package, and verify roothide `.deb`, rootless `.deb`, `.tipa`, and `.ipa`.

## Gotchas

- **Dynamic IOKit loading**: public `iPhoneOS.sdk` does not ship `IOKit/IOKitLib.h`, so `CIOKitBridge` resolves `IORegistry*` symbols at runtime via `dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)` and prefers `IORegistryEntryGetNameInPlane(..., "IODeviceTree", ...)` so the device tree root keeps its `device-tree` name matching `ioreg -a -l -p IODeviceTree`.
- **Two-stage privacy scrubbing**: beyond stripping `/options` (NVRAM) and known identifier/MAC/nonce/syscfg keys, `PrivacySanitizer` records concrete serial/MLB/UUID/ECID/MAC fingerprints before Stage 1 and scans every remaining property in Stage 2 so copies embedded in unknown blobs cannot leak.
