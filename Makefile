SWIFT_FLAGS = --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
ifneq ($(filter %/CommandLineTools/usr/bin/swiftc,$(shell xcrun --find swiftc)),)
# The standalone Swift Build backend records the deployment target as the linked SDK.
# Use SwiftPM's native backend with the active macOS SDK for the correct AppKit appearance.
SWIFT_FLAGS += --build-system native --sdk "$(shell xcrun --sdk macosx --show-sdk-path)"
endif
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/clang
export SWIFTPM_MODULECACHE_OVERRIDE := $(CURDIR)/.build/clang
APP = build/Concertino.app
APP_CHECK_DIR = .build/app-checks
LOCAL_RELAUNCH = $(APP_CHECK_DIR)/RelaunchConcertino
TUN_HELPER = $(APP_CHECK_DIR)/ConcertinoTUN
APP_CHECK_SOURCES = $(filter-out Sources/Concertino/ConcertinoApp.swift,$(wildcard Sources/Concertino/*.swift))
C_MODULES = -I Sources/CTOML/include -I Sources/CZstd/include
APP_CHECK_FLAGS = -module-cache-path "$(CURDIR)/$(APP_CHECK_DIR)/clang" $(C_MODULES)

.PHONY: app dmg test test-workflow test-app-state ci
app: $(TUN_HELPER)

$(TUN_HELPER): Scripts/ConcertinoTUN.swift Sources/Concertino/TunnelContract.swift Sources/Concertino/MihomoManifest.swift Makefile
	mkdir -p $(APP_CHECK_DIR)
	swiftc -O -parse-as-library -target "$$(uname -m)-apple-macosx14.0" -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" Scripts/ConcertinoTUN.swift Sources/Concertino/TunnelContract.swift Sources/Concertino/MihomoManifest.swift -o $@

app:
	swift build $(SWIFT_FLAGS) -c release --product Concertino
	swiftc -parse-as-library -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" Scripts/PackageApp.swift Sources/Concertino/ScoreMark.swift Sources/Concertino/MenuRefreshSymbol.swift -o .build/PackageApp
	.build/PackageApp "$$(swift build $(SWIFT_FLAGS) -c release --show-bin-path)/Concertino" Resources/Info.plist "$(APP)" "$(TUN_HELPER)"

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

test: test-app-state $(LOCAL_RELAUNCH) $(TUN_HELPER)
	mkdir -p .build/checks
	cp Sources/ConcertinoCore/api-prices.json .build/checks/
	$(CC) -O2 -std=c17 -I Sources/CTOML/include -c Sources/CTOML/tomlc17.c -o .build/checks/tomlc17.o
	swiftc -O -parse-as-library -DCONCERTINO_PORTABLE_TEST -module-cache-path "$(CLANG_MODULE_CACHE_PATH)" $(C_MODULES) Sources/ConcertinoCore/*.swift Tests/ConcertinoCoreTests/*.swift .build/checks/tomlc17.o $(APP_CHECK_DIR)/zstd.o -o .build/checks/ConcertinoChecks
	.build/checks/ConcertinoChecks
	python3 -B Tests/ConversationChecks.py .build/checks/ConcertinoChecks
	python3 -B -m unittest discover -s Tests/ProbeTests

test-workflow: app
	python3 -B Tests/AutoHandoffChecks.py "$(APP)"
	python3 -B Tests/WorkflowChecks.py "$(APP)"

# Keep checks separate from the running proxy and the update-local staging area.
# A developer's shell may still carry local install settings. CI must never
# ask Keychain for that identity or copy a helper from the live app.
ifneq ($(filter ci,$(MAKECMDGOALS)),)
unexport CONCERTINO_SIGN_IDENTITY
unexport CONCERTINO_SIGNED_APP
endif
ci: override APP := .build/ci/Concertino.app
ci: test test-workflow
	bash Tests/BundleChecks.sh "$(APP)" .build/PackageApp

test-app-state: $(APP_CHECK_DIR)/ConcertinoAppChecks
	cp -R Sources/ConcertinoCore/api-prices.json docs/mihomo.json Sources/Concertino/Marks Sources/Concertino/KaTeX Sources/Concertino/EnsembleApp Sources/Concertino/Localization/*.lproj $(APP_CHECK_DIR)/
	$(APP_CHECK_DIR)/ConcertinoAppChecks

$(APP_CHECK_DIR)/libConcertinoCore.a: $(wildcard Sources/ConcertinoCore/*.swift) $(wildcard Sources/CTOML/include/* Sources/CZstd/include/*) Makefile
	mkdir -p $(APP_CHECK_DIR)
	swiftc -parse-as-library -enable-testing $(APP_CHECK_FLAGS) -emit-library -static -emit-module -module-name ConcertinoCore -emit-module-path $(APP_CHECK_DIR)/ConcertinoCore.swiftmodule Sources/ConcertinoCore/*.swift -o $@

$(APP_CHECK_DIR)/zstd.o: Sources/CZstd/Decoder.c Sources/CZstd/zstddeclib.inc Sources/CZstd/include/CZstd.h
	mkdir -p $(APP_CHECK_DIR)
	$(CC) -O2 -std=c17 -I Sources/CZstd/include -c Sources/CZstd/Decoder.c -o $@

$(APP_CHECK_DIR)/ConcertinoAppChecks: $(APP_CHECK_DIR)/libConcertinoCore.a $(APP_CHECK_DIR)/zstd.o $(APP_CHECK_SOURCES) $(wildcard Tests/ConcertinoAppTests/*.swift) Sources/CTOML/tomlc17.c
	$(CC) -O2 -std=c17 -I Sources/CTOML/include -c Sources/CTOML/tomlc17.c -o $(APP_CHECK_DIR)/tomlc17.o
	swiftc -parse-as-library -DCONCERTINO_PORTABLE_TEST $(APP_CHECK_FLAGS) -I $(APP_CHECK_DIR) $(APP_CHECK_SOURCES) Tests/ConcertinoAppTests/*.swift $(APP_CHECK_DIR)/libConcertinoCore.a $(APP_CHECK_DIR)/tomlc17.o $(APP_CHECK_DIR)/zstd.o -lsqlite3 -o $@

# Upgrade an active local development build without overwriting the running
# app during compilation. The launcher also owns the temporary proxy.
$(LOCAL_RELAUNCH): $(APP_CHECK_DIR)/libConcertinoCore.a $(APP_CHECK_DIR)/zstd.o $(APP_CHECK_SOURCES) Sources/CTOML/tomlc17.c
	$(CC) -O2 -std=c17 -I Sources/CTOML/include -c Sources/CTOML/tomlc17.c -o $(APP_CHECK_DIR)/tomlc-relaunch.o
	swiftc -j 4 -parse-as-library -DCONCERTINO_LOCAL_RELAUNCH $(APP_CHECK_FLAGS) -I $(APP_CHECK_DIR) $(APP_CHECK_SOURCES) $(APP_CHECK_DIR)/libConcertinoCore.a $(APP_CHECK_DIR)/tomlc-relaunch.o $(APP_CHECK_DIR)/zstd.o -lsqlite3 -o $@

.PHONY: prepare-local update-local
prepare-local: $(LOCAL_RELAUNCH)
	$(MAKE) app APP=.build/local-update/Concertino.app

update-local: prepare-local
	$(LOCAL_RELAUNCH) --install $(if $(filter 1,$(RECONNECT_PROXY)),--reconnect)
