# IODump Xcode build, Debian packaging (roothide + rootless), TrollStore .tipa, and sideload .ipa

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ROOT_DIR            := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
PROJECT             := $(ROOT_DIR)/IODump.xcodeproj
SCHEME              := IODump
CONFIGURATION       ?= Release
DERIVED_DATA        ?= /private/tmp/iodump-deriveddata
APP_BUNDLE          := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)-iphoneos/IODump.app
DAEMON_BINARY       := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)-iphoneos/iodumpd
CLI_BINARY          := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)-iphoneos/iodump
PACKAGE_ID          ?= wiki.qaq.iodump
PROJECT_OBJECT_VERSION := 77

FLAVOR              ?= roothide
ifeq ($(FLAVOR),roothide)
INSTALL_PREFIX      :=
DEFAULT_ARCHITECTURE := iphoneos-arm64e
else ifeq ($(FLAVOR),rootless)
INSTALL_PREFIX      := /var/jb
DEFAULT_ARCHITECTURE := iphoneos-arm64
else
$(error FLAVOR must be roothide or rootless, got '$(FLAVOR)')
endif
PACKAGE_ARCHITECTURE ?= $(DEFAULT_ARCHITECTURE)
CONFIG_DIR          := $(ROOT_DIR)/Configuration
VERSION_CONFIG      := $(CONFIG_DIR)/Version.xcconfig
BASE_CONFIG         := $(CONFIG_DIR)/Base.xcconfig
xcconfig_setting     = $(strip $(shell awk -F= '$$1 ~ /^[[:space:]]*$(1)[[:space:]]*$$/ { gsub(/[[:space:]]/, "", $$2); print $$2; exit }' "$(VERSION_CONFIG)"))
base_xcconfig_setting = $(strip $(shell awk -F= '$$1 ~ /^[[:space:]]*$(1)[[:space:]]*$$/ { gsub(/[[:space:]]/, "", $$2); print $$2; exit }' "$(BASE_CONFIG)"))
APP_VERSION         := $(call xcconfig_setting,MARKETING_VERSION)
BUILD_NUMBER        ?= $(call xcconfig_setting,CURRENT_PROJECT_VERSION)
MINIMUM_IOS_VERSION := $(call base_xcconfig_setting,IPHONEOS_DEPLOYMENT_TARGET)
DEB_OUTPUT          ?= $(ROOT_DIR)/build/Packages/$(PACKAGE_ID)_$(APP_VERSION)_$(PACKAGE_ARCHITECTURE).deb
TIPA_OUTPUT         ?= $(ROOT_DIR)/build/Packages/IODump_$(APP_VERSION).tipa
IPA_OUTPUT          ?= $(ROOT_DIR)/build/Packages/IODump_$(APP_VERSION).ipa

XCODEBUILD_WRAPPER  := $(ROOT_DIR)/Scripts/run-xcodebuild.sh
DEB_PACKAGER        := $(ROOT_DIR)/Scripts/package-deb.sh
DEB_VERIFIER        := $(ROOT_DIR)/Scripts/verify-deb.sh
IPA_PACKAGER        := $(ROOT_DIR)/Scripts/package-ipa.sh
IPA_VERIFIER        := $(ROOT_DIR)/Scripts/verify-ipa.sh
VERSION_APPLIER     := $(ROOT_DIR)/Scripts/apply-version.sh
ACCESSIBILITY_GATE  := $(ROOT_DIR)/Scripts/check-accessibility.py
STALE_STRINGS_GATE  := $(ROOT_DIR)/Scripts/check-stale-strings.py
INVARIANTS_GATE     := $(ROOT_DIR)/Scripts/check-repo-invariants.py
SYMBOLS_GATE        := $(ROOT_DIR)/Scripts/check-symbol-availability.py
LICENSES_COLLECTOR  := $(ROOT_DIR)/Scripts/collect-licenses.py
FLOOR_AUDIT         := $(ROOT_DIR)/Scripts/audit-ios-floor.sh

APP_SOURCE_ROOTS    := "$(ROOT_DIR)/IODump" "$(ROOT_DIR)/Shared"
CONTROL_TEMPLATE    := $(ROOT_DIR)/Packaging/DEBIAN/control
ENTITLEMENTS        := $(ROOT_DIR)/Packaging/IODump.entitlements
DAEMON_ENTITLEMENTS := $(ROOT_DIR)/Packaging/IODumpd.entitlements
CLI_ENTITLEMENTS    := $(ROOT_DIR)/Packaging/IODumpCLI.entitlements
LAUNCH_DAEMON       := $(ROOT_DIR)/Packaging/wiki.qaq.iodumpd.plist

XCODEBUILD := $(XCODEBUILD_WRAPPER) \
	-project "$(PROJECT)" \
	-derivedDataPath "$(DERIVED_DATA)" \
	-skipMacroValidation \
	-skipPackagePluginValidation \
	CODE_SIGNING_ALLOWED=NO \
	CODE_SIGNING_REQUIRED=NO \
	CODE_SIGN_IDENTITY="" \
	ARCHS=arm64 \
	ONLY_ACTIVE_ARCH=YES \
	ENABLE_DEBUG_DYLIB=NO \
	CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)"

ifeq ($(APP_VERSION),)
$(error MARKETING_VERSION is missing from Configuration/Version.xcconfig)
endif
ifeq ($(BUILD_NUMBER),)
$(error CURRENT_PROJECT_VERSION is missing from Configuration/Version.xcconfig)
endif

.PHONY: checklist all help print-version print-build-number print-deb-path print-flavor set-version check harness compile build sim deb deb-roothide deb-rootless deb-all tipa ipa packages clean

all: packages

help:
	@echo "IODump:"
	@echo "  harness     Run IODumpKit tests on macOS"
	@echo "  check       Validate checklist, project, entitlements, symbols, and packaging inputs"
	@echo "  compile     Build unsigned IODump.app, iodumpd, and iodump for iPhoneOS"
	@echo "  build       Run check, harness, and compile"
	@echo "  sim         Build Debug for the iOS Simulator"
	@echo "  deb         Package and verify .deb for FLAVOR (default roothide)"
	@echo "  deb-all     Package both roothide and rootless .deb archives"
	@echo "  tipa        Package and verify TrollStore .tipa (unsandboxed app, no daemon)"
	@echo "  ipa         Package and verify sideload .ipa (no private entitlements)"
	@echo "  packages    Build and package deb-all, tipa, and ipa"
	@echo "  set-version Write VERSION=x.y.z [BUILD=n] into Configuration/Version.xcconfig"
	@echo "  clean       Remove derived data and generated packages"

print-version:
	@echo "$(APP_VERSION)"

print-build-number:
	@echo "$(BUILD_NUMBER)"

print-deb-path:
	@echo "$(DEB_OUTPUT)"

print-flavor:
	@echo "$(FLAVOR)"

set-version:
	@test -n "$(VERSION)" || { echo "usage: make set-version VERSION=1.2.3 [BUILD=42]" >&2; exit 64; }
	@"$(VERSION_APPLIER)" "$(VERSION)" $(BUILD)

checklist:
	@Scripts/check-checklist.sh CHECKLIST.md

check harness sim: checklist

check:
	@command -v xcodebuild >/dev/null || { echo "error: xcodebuild is required" >&2; exit 69; }
	@command -v ldid >/dev/null || { echo "error: ldid is required" >&2; exit 69; }
	@command -v dpkg-deb >/dev/null || { echo "error: dpkg-deb is required" >&2; exit 69; }
	@test -d "$(PROJECT)" || { echo "error: IODump.xcodeproj is missing" >&2; exit 66; }
	@"$(ROOT_DIR)/Scripts/check-gpu-entitlements.py" "$(ENTITLEMENTS)"
	@"$(ROOT_DIR)/Scripts/check-launchd-paths.py" "$(LAUNCH_DAEMON)" --substituted-by "$(DEB_PACKAGER)"
	@test -f "$(CONTROL_TEMPLATE)" || { echo "error: Debian control template is missing" >&2; exit 66; }
	@test -x "$(DEB_PACKAGER)" || { echo "error: package-deb.sh is not executable" >&2; exit 66; }
	@test -x "$(DEB_VERIFIER)" || { echo "error: verify-deb.sh is not executable" >&2; exit 66; }
	@test -x "$(IPA_PACKAGER)" || { echo "error: package-ipa.sh is not executable" >&2; exit 66; }
	@test -x "$(IPA_VERIFIER)" || { echo "error: verify-ipa.sh is not executable" >&2; exit 66; }
	@test -x "$(VERSION_APPLIER)" || { echo "error: apply-version.sh is not executable" >&2; exit 66; }
	@test -x "$(ACCESSIBILITY_GATE)" || { echo "error: check-accessibility.py is not executable" >&2; exit 66; }
	@test -x "$(SYMBOLS_GATE)" || { echo "error: check-symbol-availability.py is not executable" >&2; exit 66; }
	@test -x "$(STALE_STRINGS_GATE)" || { echo "error: check-stale-strings.py is not executable" >&2; exit 66; }
	@test -x "$(INVARIANTS_GATE)" || { echo "error: check-repo-invariants.py is not executable" >&2; exit 66; }
	@test -x "$(LICENSES_COLLECTOR)" || { echo "error: collect-licenses.py is not executable" >&2; exit 66; }
	@test -x "$(FLOOR_AUDIT)" || { echo "error: audit-ios-floor.sh is not executable" >&2; exit 66; }
	@grep -Fq "collect-licenses.py" "$(PROJECT)/project.pbxproj" \
		|| { echo "error: project.pbxproj is missing the Collect Licenses build phase" >&2; exit 65; }
	@for xcconfig in Version Base Development Release; do \
		test -f "$(CONFIG_DIR)/$$xcconfig.xcconfig" || { echo "error: Configuration/$$xcconfig.xcconfig is missing" >&2; exit 66; }; \
	done
	@[[ "$(APP_VERSION)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]] || { echo "error: MARKETING_VERSION must look like 1.2.3, got '$(APP_VERSION)'" >&2; exit 65; }
	@[[ "$(BUILD_NUMBER)" =~ ^[0-9]+$$ ]] || { echo "error: CURRENT_PROJECT_VERSION must be an integer, got '$(BUILD_NUMBER)'" >&2; exit 65; }
	@[[ "$(MINIMUM_IOS_VERSION)" =~ ^[0-9]+\.[0-9]+$$ ]] || { echo "error: IPHONEOS_DEPLOYMENT_TARGET must look like 15.0, got '$(MINIMUM_IOS_VERSION)'" >&2; exit 65; }
	@grep -qE '(MARKETING_VERSION|CURRENT_PROJECT_VERSION) =' "$(PROJECT)/project.pbxproj" \
		&& { echo "error: versions must live in Configuration/Version.xcconfig, not project.pbxproj" >&2; exit 65; } || true
	@grep -q 'IPHONEOS_DEPLOYMENT_TARGET' "$(PROJECT)/project.pbxproj" \
		&& { echo "error: deployment target must live in Configuration/Base.xcconfig, not project.pbxproj" >&2; exit 65; } || true
	@grep -Fq "Depends: firmware (>= $(MINIMUM_IOS_VERSION))" "$(CONTROL_TEMPLATE)" \
		|| { echo "error: Debian firmware dependency must match iOS $(MINIMUM_IOS_VERSION)" >&2; exit 65; }
	@objver="$$(sed -n 's/^[[:space:]]*objectVersion = \([0-9]*\);.*/\1/p' "$(PROJECT)/project.pbxproj")"; \
		[[ "$$objver" == "$(PROJECT_OBJECT_VERSION)" ]] || { echo "error: project.pbxproj objectVersion must stay $(PROJECT_OBJECT_VERSION), got '$$objver'" >&2; exit 65; }
	@if (( $$(cut -d. -f1 <<<"$(MINIMUM_IOS_VERSION)") < 16 )); then \
		hits="$$(grep -rnE 'XPC_(TYPE|ERROR)_[A-Z]|XPC_ARRAY_APPEND' --include='*.swift' "$(ROOT_DIR)" || true)"; \
		if [[ -n "$$hits" ]]; then \
			echo "error: XPC SDK macros named in Swift link libswiftXPC.dylib, which iOS $(MINIMUM_IOS_VERSION) does not have; use AppXPC (Shared/Protocol/AppXPC.swift):" >&2; \
			echo "$$hits" >&2; exit 65; \
		fi; \
	fi
	@"$(ACCESSIBILITY_GATE)" $(APP_SOURCE_ROOTS)
	@"$(SYMBOLS_GATE)" "$(MINIMUM_IOS_VERSION)" "$(ROOT_DIR)/IODump"
	@"$(STALE_STRINGS_GATE)" "$(ROOT_DIR)/IODump"
	@"$(INVARIANTS_GATE)" "$(ROOT_DIR)"
	@plutil -lint "$(ENTITLEMENTS)" "$(DAEMON_ENTITLEMENTS)" "$(CLI_ENTITLEMENTS)" "$(LAUNCH_DAEMON)"
	@for hook in postinst prerm postrm; do \
		sh -n "$(ROOT_DIR)/Packaging/DEBIAN/$$hook"; \
		grep -nE '[A-Za-z0-9_@]2>' "$(ROOT_DIR)/Packaging/DEBIAN/$$hook" \
			&& { echo "error: $$hook has a word glued to a redirect" >&2; exit 65; } || true; \
		grep -q 'uicache' "$(ROOT_DIR)/Packaging/DEBIAN/$$hook" \
			&& { echo "error: $$hook must not call uicache; uikittools triggers register the app" >&2; exit 65; } || true; \
	done
	@targets="$$(xcodebuild -project "$(PROJECT)" -list)"; \
	grep -F "IODumpd" <<<"$$targets" >/dev/null; \
	grep -F "IODumpCLI" <<<"$$targets" >/dev/null; \
	grep -F "IODump" <<<"$$targets" >/dev/null

harness:
	swift test --package-path "$(ROOT_DIR)/Packages/IODumpKit" --scratch-path /private/tmp/iodump-spm

compile: check
	XCBUILD_LABEL=build-ios $(XCODEBUILD) \
		-configuration "$(CONFIGURATION)" \
		-scheme "$(SCHEME)" \
		-destination "generic/platform=iOS" \
		build

build: check $(if $(SKIP_HARNESS),,harness) compile

sim: check
	XCBUILD_LABEL=build-sim $(XCODEBUILD_WRAPPER) \
		-project "$(PROJECT)" \
		-derivedDataPath "$(DERIVED_DATA)-sim" \
		-configuration Debug \
		-scheme "$(SCHEME)" \
		-destination "generic/platform=iOS Simulator" \
		CODE_SIGNING_ALLOWED=NO \
		CODE_SIGNING_REQUIRED=NO \
		CODE_SIGN_IDENTITY="" \
		ENABLE_DEBUG_DYLIB=NO \
		build

_package-deb:
	"$(FLOOR_AUDIT)" "$(MINIMUM_IOS_VERSION)" \
		"$(APP_BUNDLE)" \
		"$(DAEMON_BINARY)" \
		"$(CLI_BINARY)"
	"$(DEB_PACKAGER)" \
		"$(APP_BUNDLE)" \
		"$(DAEMON_BINARY)" \
		"$(CLI_BINARY)" \
		"$(CONTROL_TEMPLATE)" \
		"$(ENTITLEMENTS)" \
		"$(DAEMON_ENTITLEMENTS)" \
		"$(CLI_ENTITLEMENTS)" \
		"$(LAUNCH_DAEMON)" \
		"$(DEB_OUTPUT)" \
		"$(PACKAGE_ID)" \
		"$(APP_VERSION)" \
		"$(PACKAGE_ARCHITECTURE)" \
		"$(FLAVOR)" \
		"$(INSTALL_PREFIX)"
	"$(DEB_VERIFIER)" \
		"$(DEB_OUTPUT)" \
		"$(PACKAGE_ID)" \
		"$(APP_VERSION)" \
		"$(PACKAGE_ARCHITECTURE)" \
		"$(INSTALL_PREFIX)"

_package-tipa:
	"$(IPA_PACKAGER)" \
		"$(APP_BUNDLE)" \
		tipa \
		"$(TIPA_OUTPUT)" \
		"$(APP_VERSION)" \
		"$(ENTITLEMENTS)"
	"$(IPA_VERIFIER)" \
		"$(TIPA_OUTPUT)" \
		tipa \
		"$(APP_VERSION)" \
		"$(MINIMUM_IOS_VERSION)"

_package-ipa:
	"$(IPA_PACKAGER)" \
		"$(APP_BUNDLE)" \
		ipa \
		"$(IPA_OUTPUT)" \
		"$(APP_VERSION)"
	"$(IPA_VERIFIER)" \
		"$(IPA_OUTPUT)" \
		ipa \
		"$(APP_VERSION)" \
		"$(MINIMUM_IOS_VERSION)"

deb: build _package-deb

deb-roothide:
	@$(MAKE) --no-print-directory deb FLAVOR=roothide

deb-rootless:
	@$(MAKE) --no-print-directory deb FLAVOR=rootless

deb-all: build
	@$(MAKE) --no-print-directory _package-deb FLAVOR=roothide
	@$(MAKE) --no-print-directory _package-deb FLAVOR=rootless

tipa: build _package-tipa

ipa: build _package-ipa

packages: build
	@$(MAKE) --no-print-directory _package-deb FLAVOR=roothide
	@$(MAKE) --no-print-directory _package-deb FLAVOR=rootless
	@$(MAKE) --no-print-directory _package-tipa
	@$(MAKE) --no-print-directory _package-ipa

clean:
	rm -rf "$(DERIVED_DATA)" "$(DERIVED_DATA)-sim"
	rm -rf "$(ROOT_DIR)/build/Packages"
