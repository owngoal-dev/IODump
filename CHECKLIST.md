# IODump — Checklist

One time, before shipping. `make check` runs `Scripts/check-checklist.sh` first,
and every build target depends on it.

## Identity and rename

- [x] The daemon shape is chosen (on-demand) and is the one-sentence idea at the top of `AGENTS.md`.
- [x] `Scripts/`, `Makefile`, `.gitignore` and the release workflow are adapted from the on-demand sibling shape (`Inspector` + `Irisin` CI/Release + `Fila`-style `.tipa`/`.ipa`), and `.gitignore` ignores `.build/` and `.swiftpm/`.
- [x] `grep -rn '@[A-Z_]*@' --exclude-dir=.git .` shows only the packager's tokens (`@PREFIX@`, `@VERSION@`, `@ARCHITECTURE@`, `@FLAVOR@`, `@INSTALLED_SIZE@`).
- [x] The sibling-name sweep prints nothing, `DERIVED_DATA`, `mktemp` prefixes and the workflow's `concurrency.group` included.
- [x] The bundle id (`wiki.qaq.iodump`), daemon id (`wiki.qaq.iodumpd`), Mach service (`wiki.qaq.iodump.service`) and client entitlement (`wiki.qaq.iodump.client`) are all named after this app and shared with no other.
- [x] The hooks survived the rename: `grep -nE '[A-Za-z0-9_@]2>' Packaging/DEBIAN/*` prints nothing and `wiki.qaq.iodumpd` appears once in each hook.
- [x] `AGENTS.md` has no placeholder left and no section that is untrue here; there is no `CLAUDE.md`, and no file names a package manager.

## Daemon and trust boundary

- [x] The wire is a closed list of operations (`hello`, `dump`) written down in `AGENTS.md`; none of them is `exec(path, argv)`.
- [x] The authenticator's checks and their order are written down, `platform-application` is required on both sides (`Packaging/IODump.entitlements`, `Packaging/IODumpCLI.entitlements`, `IODumpd/PeerAuthenticator.swift`), and the `.app` container-mirror fallback uses generic whole-bundle root-owned SHA-256 verification.
- [x] The backend is resolved at runtime: `hello` answers an enum carrying the install root (`.privileged(installRoot:)` vs `.inProcess`), and no build flag or compilation condition tells the wrappers apart.
- [x] A missing daemon is *Connecting…*; the fallback grace period is a duration (3 seconds from first miss), and the hello timeout is bounded (5 seconds) and guarded by connection generation.
- [x] Every optional key in `Packaging/wiki.qaq.iodumpd.plist` (`KeepAlive`, `RunAtLoad`, `AbandonProcessGroup`, `ProcessType`) matches the on-demand shape.
- [x] `Scripts/check-launchd-paths.py` is copied in and wired into `make check` against `Packaging/wiki.qaq.iodumpd.plist` (uses `@PREFIX@/usr/libexec/iodumpd`; no watched/system paths needing `@ROOTFS@`).
- [x] Nothing third-party links into `IODumpd`, and `IODumpCLI` (`/usr/bin/iodump`) is documented in `AGENTS.md` as the second authenticated peer.

## Bootstrap detection

- [x] No install prefix is written in Swift: `iodumpd` derives it from its own `proc_pidpath` and refuses to start from an unrecognised path.
- [x] `Shared/RoothideRoot.swift` is in the project unchanged and is the only bootstrap check made before `hello`.
- [x] Every path is canonicalised (`realpath(3)`, NUL rejected) before a decision is made about it.

## Packaging and entitlements

- [x] The entitlement files and launchd plist carry IODump's names; `HELPER.entitlements` was deleted (on-demand daemon, no helper-per-job).
- [x] The App Group key was deleted from `Packaging/IODump.entitlements` and `Configuration/Base.xcconfig` (IODump ships no app extension).
- [x] `storage.AppDataContainers` is removed from both app and daemon; `storage.AppBundles` is removed from the app and retained only on `IODumpd` so `PeerAuthenticator` can verify container-hosted bundle mirrors.
- [x] `com.apple.security.iokit-user-client-class` (and its `.exception.` mirror) is present in `Packaging/IODump.entitlements` and verified by `Scripts/check-gpu-entitlements.py` in `make check`.
- [x] `Packaging/DEBIAN/control` depends on `firmware (>= 15.0)`, `uikittools` and `launchctl`; no hook calls `uicache`; `postinst`, `prerm` and `postrm` boot out `system`, `user/501` and `gui/501`.
- [x] `postinst` makes `/var/mobile/Documents/wiki.qaq.iodump` level by level for mobile (no `mkdir -p` as root, refuses symlinks), and the app writes exported `.iotd` files inside that folder when unsandboxed.
- [x] Versions and the deployment target live in `Configuration/*.xcconfig` only, `objectVersion` is pinned at 77, `make check` rejects both, and CI passes `BUILD_NUMBER` on the `xcodebuild` command line without dirtying `Version.xcconfig`.
- [x] Floor is iOS 15.0; `audit-ios-floor.sh` and `check-symbol-availability.py` are in `Scripts/` and wired into `make check` / packaging; XPC constants go through `Shared/XPCShim` only.
- [x] `package-deb.sh` and `package-ipa.sh` ad-hoc sign every embedded library via `sign-frameworks.sh`, re-read entitlements from signed binaries, and grep every binary for private build paths.

## App lifecycle

- [x] `IODump/main.swift` calls `UIApplicationMain` by hand after `SceneRestorationReset.removeSavedState()` and `AppDelegate` is not `@main`.
- [x] `IODump/Application/ExecutableWatch.swift` is in the project unchanged and started once early in `didFinishLaunching`.
- [x] `IODump/Application/QuietExit.swift` is in the project unchanged and is the only caller of `exit` in the app.
- [x] The root is a single `UINavigationController` stack with a Settings bar button (fewer than four top-level pages; no hidden tab bar).

## Accessibility

- [x] `Scripts/check-accessibility.py` is copied in and wired into `make check`.
- [x] Every icon-only button and bar button item has an `accessibilityLabel` set beside the state it describes, and no label duplicates what `UIListContentConfiguration` already reads.
- [x] Visual-only state uses traits / `accessibilityValue`, and nothing posts `.layoutChanged` on routine view updates.

## Assets and icons

- [x] The app icon is never looked up by name: in-app About UI uses `AppIconMark`, and `check-repo-invariants.py` rejects `UIImage(named: "AppIcon")`.
- [x] Not applicable: IODump does not display icons of other installed apps.
- [x] `AppIcon.appiconset` ships three 1024x1024 JPEGs (Any, Dark, Tinted) with no `.icon` in any target.
- [x] `Documents/Site/icon.png` and `Documents/Site/banner.png` exist, and `Documents/Site/depiction.json` points `headerImage` at `banner.png`.

## Strings and licences

- [x] Manual catalogue discipline is chosen (`extractionState: "manual"` on every key in `IODump/Resources/Localizable.xcstrings`), enforced by `check-repo-invariants.py`.
- [x] `Scripts/check-stale-strings.py` is copied in and wired into `make check`.
- [x] Single app target source root (`IODump/`) is used for `Localizable.xcstrings`; `IODumpd`, `IODumpCLI` and `Packages/IODumpKit` hold non-UI strings.
- [x] Scanned licence discipline is chosen: `Scripts/collect-licenses.py`, the `Collect Licenses` build phase in `IODump.xcodeproj`, `LicensesViewController`, and the `Licenses.json` packaging gates are all wired in from day one.
- [x] `LICENSE` names OwnGoal Studio (2026, MIT), and IODump links zero GPL/LGPL third-party dependencies.

## Release and debugging

- [x] `ci.yml` and `release.yml` are paired: CI builds and retains `iodump-<sha>` for 30 days; Release waits for CI, compiles nothing, verifies `SHA256SUMS`, and publishes the verified artifacts.
- [x] The release workflow is named `Release`, shaped test ‖ build → release, and includes `IODump_<version>_dSYMs.zip` in `SHA256SUMS`.
- [x] CI concurrency keys pushes on `github.sha` and pull requests on `github.ref`.
- [x] `Documents/Releases/0.1.0.md` is written in the repository ahead of tagging.
- [x] Pages workflow deploys `Documents/Site/` via GitHub Actions and `manifest.json` points its icon at `https://owngoal-dev.github.io/IODump/icon.png`.
- [x] Release builds use `dwarf-with-dsym` and archive `.dSYM` bundles with the release.
- [x] The sensitive-information read-through before every push, tag, and release is documented in `AGENTS.md`.
