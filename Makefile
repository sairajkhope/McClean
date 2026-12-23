APP := build/McClean.app
BIN := $(APP)/Contents/MacOS
export MACOSX_DEPLOYMENT_TARGET := 14.0

.PHONY: all run test check
all: $(APP)/Contents/_CodeSignature/CodeResources

YARA := build/vendor/libyara-4.6.0/libyara.a
$(YARA): scripts/yara.sh docs/YARA-LICENSE.txt
	bash scripts/yara.sh

build/AppIcon.icns: scripts/icon.swift
	mkdir -p build/AppIcon.iconset
	swift scripts/icon.swift
	iconutil -c icns build/AppIcon.iconset

$(APP)/Contents/_CodeSignature/CodeResources: $(YARA) scripts/sign.sh scripts/notices.py LICENSE .cargo/config.toml Cargo.toml Cargo.lock $(wildcard src/*.rs ui/*.swift) ui/Info.plist build/AppIcon.icns scripts/UpdateJob.swift scripts/Monitor.swift scripts/sparkle.sh $(wildcard vendor/sparkle-cli/*) docs/YARA-LICENSE.txt Makefile
	cargo build --release --locked
	rm -rf build/McClean.app
	mkdir -p $(BIN) $(APP)/Contents/Resources
	cp ui/Info.plist $(APP)/Contents/
	cp build/AppIcon.icns LICENSE docs/YARA-LICENSE.txt $(APP)/Contents/Resources/
	python3 scripts/notices.py > $(APP)/Contents/Resources/Rust-LICENSES.txt
	cp target/release/mcclean $(BIN)/scanner
	swiftc -Osize -whole-module-optimization -o $(BIN)/McClean ui/*.swift
	swiftc -Osize -whole-module-optimization -o $(BIN)/daily-updates ui/UpdateCore.swift ui/Background.swift ui/Maintenance.swift ui/History.swift ui/Rollback.swift scripts/UpdateJob.swift
	swiftc -Osize -whole-module-optimization -o $(BIN)/file-monitor ui/UpdateCore.swift ui/Background.swift scripts/Monitor.swift
	sh scripts/sparkle.sh $(APP)
	bash scripts/sign.sh $(APP) -
	touch $@

test: native-test
	cargo test --locked
	swiftc -warnings-as-errors -typecheck ui/*.swift

check: all test
	cargo clippy --all-targets --locked -- -D warnings
	cargo fmt --check
	sh tests/monitor.sh

run: all
	open $(APP)

.PHONY: native-test
native-test: all
	mkdir -p build/tests
	cp $(BIN)/scanner build/tests/scanner
	swiftc -o build/tests/native -D TESTING ui/*.swift tests/Native.swift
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

release: check
	cargo audit
	bash scripts/package.sh release

source:
	@set -eu; version=$$(plutil -extract CFBundleShortVersionString raw ui/Info.plist); \
	test -z "$$(git status --porcelain)"; \
	mkdir -p build/dist; \
	git archive --format=zip --prefix="McClean-$$version/" -o "build/dist/McClean-$$version-source.zip" HEAD; \
	cd build/dist; shasum -a 256 "McClean-$$version-source.zip" > "McClean-$$version-source.zip.sha256"
