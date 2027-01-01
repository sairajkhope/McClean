APP := build/Lightning\ McClean.app
BIN := $(APP)/Contents/MacOS
export MACOSX_DEPLOYMENT_TARGET := 14.0

.PHONY: all run test check
all: $(APP)/Contents/_CodeSignature/CodeResources

YARA := build/vendor/libyara-4.6.0/libyara.a
$(YARA): scripts/yara.sh docs/YARA-LICENSE.txt
	bash scripts/yara.sh

build/AppIcon.icns: scripts/icon.swift ui/Brand.swift
	mkdir -p build/AppIcon.iconset
	swiftc -o build/draw-icon ui/Brand.swift scripts/icon.swift
	build/draw-icon
	iconutil -c icns build/AppIcon.iconset

$(APP)/Contents/_CodeSignature/CodeResources: $(YARA) scripts/sign.sh scripts/notices.py LICENSE .cargo/config.toml Cargo.toml Cargo.lock $(wildcard src/*.rs ui/*.swift) ui/Info.plist ui/MenuInfo.plist scripts/Menu.swift build/AppIcon.icns scripts/UpdateJob.swift scripts/Monitor.swift scripts/sparkle.sh $(wildcard vendor/sparkle-cli/*) docs/YARA-LICENSE.txt Makefile
	cargo build --release --locked
	rm -rf $(APP)
	mkdir -p $(BIN) $(APP)/Contents/Resources
	cp ui/Info.plist $(APP)/Contents/
	cp build/AppIcon.icns LICENSE docs/YARA-LICENSE.txt $(APP)/Contents/Resources/
	python3 scripts/notices.py > $(APP)/Contents/Resources/Rust-LICENSES.txt
	cp target/release/mcclean $(BIN)/scanner
	swiftc $(SWIFT_UI_FLAGS) -Osize -whole-module-optimization -o $(BIN)/LightningMcClean ui/*.swift
	swiftc -Osize -whole-module-optimization -o $(BIN)/daily-updates ui/UpdateCore.swift ui/Background.swift ui/Maintenance.swift ui/History.swift ui/Rollback.swift scripts/UpdateJob.swift
	swiftc -Osize -whole-module-optimization -o $(BIN)/file-monitor ui/UpdateCore.swift ui/Background.swift scripts/Monitor.swift
	sh scripts/sparkle.sh $(APP)
	mkdir -p $(APP)/Contents/Helpers/LightningMenu.app/Contents/MacOS
	cp ui/MenuInfo.plist $(APP)/Contents/Helpers/LightningMenu.app/Contents/Info.plist
	swiftc $(SWIFT_UI_FLAGS) -Osize -whole-module-optimization -D MENU_HOST -o $(APP)/Contents/Helpers/LightningMenu.app/Contents/MacOS/LightningMenu ui/*.swift scripts/Menu.swift
	bash scripts/sign.sh $(APP) -
	touch "$@"

test: native-test
	cargo test --locked
	swiftc -warnings-as-errors -typecheck ui/*.swift

check: all test branding-test
	cargo clippy --all-targets --locked -- -D warnings
	cargo fmt --check
	sh tests/monitor.sh
	bash tests/cli_install.sh
	python3 tests/test_mcp.py
	python3 tests/test_homebrew.py
	python3 tests/test_desktop_tap.py
	bash tests/completions.sh

run: all
	open $(APP)

.PHONY: branding-test
branding-test:
	python3 tests/branding.py

.PHONY: native-test
native-test: all
	mkdir -p build/tests
	cp $(BIN)/scanner build/tests/scanner
	swiftc -o build/tests/native -D TESTING ui/*.swift tests/Native.swift tests/*Tests.swift
	build/tests/native

.PHONY: background-bench bench-helper
bench-helper: all
	mkdir -p build/bench
	swiftc -Osize -whole-module-optimization -D TESTING -o build/bench/bench ui/*.swift tests/Bench.swift

background-bench: bench-helper
	python3 scripts/background_benchmark.py --live-check

.PHONY: package release source
package: all
	bash scripts/package.sh local

release: release-preflight check
	cargo audit
	bash scripts/package.sh release

source:
	@set -eu; version=$$(plutil -extract CFBundleShortVersionString raw ui/Info.plist); \
	test -z "$$(git status --porcelain)"; \
	mkdir -p build/dist; \
	git archive --format=zip --prefix="Lightning-McClean-$$version/" -o "build/dist/Lightning-McClean-$$version-source.zip" HEAD; \
	cd build/dist; shasum -a 256 "Lightning-McClean-$$version-source.zip" > "Lightning-McClean-$$version-source.zip.sha256"

BINDIR ?= $(HOME)/.local/bin

# Generate local recipes from the exact source ZIP and checksum to be published.
# This step never pushes changes or modifies an installed Homebrew tap.
GITHUB_REPOSITORY ?= sairajkhope/McClean
.PHONY: tap
tap:
	@set -eu; version=$$(plutil -extract CFBundleShortVersionString raw ui/Info.plist); \
	dest=build/homebrew/Formula; mkdir -p "$$dest"; \
	stage=$$(mktemp -d build/homebrew/recipes.XXXXXXXX); \
	python3 scripts/homebrew-formula.py --repository "$(GITHUB_REPOSITORY)" --version "$$version" --source > "$$stage/mcclean.rb"; \
	python3 scripts/homebrew-desktop.py --repository "$(GITHUB_REPOSITORY)" --version "$$version" > "$$stage/mcclean-desktop.rb"; \
	for file in "$$stage"/*.rb; do ruby -c "$$file"; done; \
	mv "$$stage"/*.rb "$$dest/"; rmdir "$$stage"; \
	echo "Verified both source formulas in $$dest"

.PHONY: cli install-cli package-cli bench-cli bench-search
cli: $(YARA)
	cargo build --release --locked

install-cli: cli
	bash scripts/install-cli.sh "$(BINDIR)"

package-cli: cli
	bash scripts/package-cli.sh

bench-cli: cli
	python3 scripts/cli_benchmark.py

bench-search:
	mkdir -p build/bench
	swiftc -Osize -whole-module-optimization -D TESTING -o build/bench/search ui/*.swift tests/SearchTiming.swift
	build/bench/search

.PHONY: release-preflight release-cli
release-preflight:
	bash scripts/release-preflight.sh

release-cli: release-preflight check
	cargo audit
	bash scripts/release-cli.sh
