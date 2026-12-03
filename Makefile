SWIFT_FLAGS = --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
ifneq ($(filter %/CommandLineTools/usr/bin/swiftc,$(shell xcrun --find swiftc)),)
# The standalone Swift Build backend records the deployment target as the linked SDK.
# Use SwiftPM's native backend with the active macOS SDK for the correct AppKit appearance.
SWIFT_FLAGS += --build-system native --sdk "$(shell xcrun --sdk macosx --show-sdk-path)"
endif
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/clang
export SWIFTPM_MODULECACHE_OVERRIDE := $(CURDIR)/.build/clang
APP = build/Concertino.app

.PHONY: app dmg test test-workflow
app:
	swift build $(SWIFT_FLAGS) -c release --product Concertino
	swiftc -parse-as-library -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" Scripts/PackageApp.swift Sources/Concertino/ScoreMark.swift -o .build/PackageApp
	.build/PackageApp "$$(swift build $(SWIFT_FLAGS) -c release --show-bin-path)/Concertino" Resources/Info.plist "$(APP)"

dmg: app
	@set -eu; \
	stage=$$(mktemp -d "build/.dmg-XXXXXX"); \
	trap 'rm -rf "$$stage"' EXIT; \
	version=$$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$(APP)/Contents/Info.plist"); \
	arch=$$(lipo -archs "$(APP)/Contents/MacOS/Concertino" | tr ' ' '-'); \
	mkdir "$$stage/contents"; \
	ditto "$(APP)" "$$stage/contents/Concertino.app"; \
	ln -s /Applications "$$stage/contents/Applications"; \
	hdiutil create -volname Concertino -srcfolder "$$stage/contents" -format UDZO "$$stage/image.dmg"; \
	hdiutil verify "$$stage/image.dmg"; \
	mv -f "$$stage/image.dmg" "build/Concertino-$$version-$$arch.dmg"

test:
	mkdir -p .build/checks
	$(CC) -O2 -std=c17 -I Sources/CTOML/include -c Sources/CTOML/tomlc17.c -o .build/checks/tomlc17.o
	swiftc -O -parse-as-library -DCONCERTINO_PORTABLE_TEST -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" -I Sources/CTOML/include Sources/ConcertinoCore/*.swift Tests/ConcertinoCoreTests/*.swift .build/checks/tomlc17.o -o .build/checks/ConcertinoChecks
	.build/checks/ConcertinoChecks
	python3 -B -m unittest discover -s Tests/ProbeTests

test-workflow: app
	python3 -B Tests/WorkflowChecks.py "$(APP)"
