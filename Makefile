XCODE ?= /Applications/Xcode.app/Contents/Developer
IOS_XCODE ?= /Applications/Xcode-27.2.app/Contents/Developer
MODEL ?= uvr
THREADS ?= 4
SAMPLE ?= Samples/qi-feng-le-zh.wav
APP ?= .build/XcodeBuild/Build/Products/Release/DemixMac.app

# iOS device install. Override on the command line, e.g.
#   make install DEVICE_ID=<UDID> TEAM_ID=<TEAM_ID>
# `make devices` lists the UDIDs devicectl can see.
DEVICE_ID ?=
TEAM_ID ?=
BUNDLE_ID ?= com.example.demix
# Kept outside the repo so the ~180 MB of SwiftPM binary artifacts survive
# `make clean`; the free-account profile only lasts 7 days, so re-signing
# should not re-download anything.
DERIVED_DATA ?= $(HOME)/Library/Caches/demix/DerivedData
INSTALL_APP := $(DERIVED_DATA)/Build/Products/Release-iphoneos/Demix.app

.PHONY: setup binaries models htdemucs project check build mac run-mac devices install run clean

setup: binaries models project

binaries:
	bash scripts/download_binaries.sh

models:
	bash scripts/download_models.sh

htdemucs:
	bash scripts/download_htdemucs.sh

project:
	bash scripts/setup_xcodegen.sh
	Tools/xcodegen generate

check:
	DEVELOPER_DIR=$(XCODE) swift run --package-path Packages/DemixCore separation-check \
		$(SAMPLE) --model $(MODEL) --threads $(THREADS) --chunked

run-cli:
	DEVELOPER_DIR=$(XCODE) swift run --package-path Packages/DemixCore separation-check \
		$(SAMPLE) --model $(MODEL) --threads $(THREADS)

# iOS target (requires an installed iOS platform/runtime)
build: project
	DEVELOPER_DIR=$(IOS_XCODE) xcodebuild \
		-project Demix.xcodeproj \
		-scheme Demix \
		-destination 'generic/platform=iOS' \
		-derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO \
		build

devices:
	DEVELOPER_DIR=$(IOS_XCODE) xcrun devicectl list devices

# Build, sign with the free personal team (profile refreshed automatically)
# and install on the connected iPhone.
install: project
	@test -n "$(DEVICE_ID)" || (echo "Set DEVICE_ID=<UDID> (see make devices)"; exit 1)
	@test -n "$(TEAM_ID)" || (echo "Set TEAM_ID=<Apple team id>"; exit 1)
	DEVELOPER_DIR=$(IOS_XCODE) xcodebuild \
		-project Demix.xcodeproj \
		-scheme Demix \
		-destination 'platform=iOS,id=$(DEVICE_ID)' \
		-configuration Release \
		-allowProvisioningUpdates \
		DEVELOPMENT_TEAM=$(TEAM_ID) \
		-derivedDataPath $(DERIVED_DATA) \
		build
	DEVELOPER_DIR=$(IOS_XCODE) xcrun devicectl device install app \
		--device $(DEVICE_ID) \
		"$(INSTALL_APP)"

# Phone must be unlocked and trusted; otherwise the launch fails with
# "device was not, or could not be, unlocked".
run: install
	DEVELOPER_DIR=$(IOS_XCODE) xcrun devicectl device process launch \
		--device $(DEVICE_ID) \
		$(BUNDLE_ID)

# macOS verification target: same app code, runs without an iOS runtime.
# Signed with the personal team so the microphone TCC grant survives rebuilds.
mac: project
	@test -n "$(TEAM_ID)" || (echo "Set TEAM_ID=<Apple team id> for signed Mac build"; exit 1)
	DEVELOPER_DIR=$(XCODE) xcodebuild \
		-project Demix.xcodeproj \
		-scheme DemixMac \
		-configuration Release \
		-destination 'platform=macOS' \
		-derivedDataPath .build/XcodeBuild \
		-allowProvisioningUpdates \
		DEVELOPMENT_TEAM=$(TEAM_ID) \
		build

# Launch through LaunchServices (`open`) instead of exec'ing the binary, so
# macOS attributes microphone access to DemixMac rather than the terminal.
run-mac: mac
	open -n "$(APP)" \
		--env DEMIX_AUTOLOAD=$(CURDIR)/$(SAMPLE) \
		--env DEMIX_AUTOPLAY=1

clean:
	rm -rf .build build Packages/DemixCore/.build Tools/xcodegen-extract Tools/xcodegen.zip
