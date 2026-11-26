SWIFT_FLAGS = --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
ifneq ($(filter %/CommandLineTools/usr/bin/swiftc,$(shell xcrun --find swiftc)),)
# The standalone Swift Build backend records the deployment target as the linked SDK.
# Use SwiftPM's native backend with the active macOS SDK for the correct AppKit appearance.
SWIFT_FLAGS += --build-system native --sdk "$(shell xcrun --sdk macosx --show-sdk-path)"
endif
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/clang
export SWIFTPM_MODULECACHE_OVERRIDE := $(CURDIR)/.build/clang
APP = build/Concertino.app

.PHONY: app test
app:
	swift build $(SWIFT_FLAGS) -c release --product Concertino
	swiftc -parse-as-library -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" Scripts/PackageApp.swift Sources/Concertino/ScoreMark.swift -o .build/PackageApp
	.build/PackageApp "$$(swift build $(SWIFT_FLAGS) -c release --show-bin-path)/Concertino" Resources/Info.plist "$(APP)"

test:
	mkdir -p .build/checks
	swiftc -O -parse-as-library -DCONCERTINO_PORTABLE_TEST -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" Sources/ConcertinoCore/*.swift Tests/ConcertinoCoreTests/*.swift -o .build/checks/ConcertinoChecks
	.build/checks/ConcertinoChecks
