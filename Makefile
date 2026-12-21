.PHONY: all setup-hooks test clean rust-test swift-test lint rust-lint swift-lint swift-build \
       macos-build check \
       xcframework swift-bindings libdivecomputer-xcframework verify help \
       version-check version-sync security audit deny mutants \
       coverage rust-coverage swift-coverage coverage-report \
       iphone iphone-build iphone-install iphone-launch
# ──────────────────────────────────────────────────────────────
# Default target
# ──────────────────────────────────────────────────────────────
all: xcframework swift-build

# ──────────────────────────────────────────────────────────────
# Set up
# ──────────────────────────────────────────────────────────────
# Install tracked Git hooks (pre-commit + pre-push)
setup-hooks:
	git config core.hooksPath scripts/githooks
	@echo "Git hooks enabled (core.hooksPath -> scripts/githooks)"

# ──────────────────────────────────────────────────────────────
# Rust compute core
# ──────────────────────────────────────────────────────────────

# Build XCFramework from Rust sources for all Apple platforms
xcframework:
	./core/build-xcframework.sh

# Regenerate Swift bindings from the UDL definition
# (build-xcframework.sh generates bindings as part of the build)
swift-bindings: xcframework

# Run Rust tests
rust-test:
	cd core && cargo test --locked

# Lint Rust code
rust-lint:
	cd core && cargo fmt --check
	cd core && cargo clippy --locked --all-targets --all-features -- -D warnings

# Lint Swift code
swift-lint:
	swiftlint lint --strict --config .swiftlint.yml

# ──────────────────────────────────────────────────────────────
# libdivecomputer (optional — only needed for BLE dive computer import)
# ──────────────────────────────────────────────────────────────
libdivecomputer-xcframework:
	./libdivecomputer/build-xcframework.sh

# ──────────────────────────────────────────────────────────────
# Swift package (depends on XCFramework being built)
# ──────────────────────────────────────────────────────────────

# Build the Swift package (verifies xcframework is linkable)
swift-build: swift-bindings
	cd apple/DivelogCore && swift build

# Run Swift tests (rebuilds xcframework + bindings first if Rust sources changed)
swift-test: swift-bindings
	cd apple/DivelogCore && swift test

# ──────────────────────────────────────────────────────────────
# Aggregate targets
# ──────────────────────────────────────────────────────────────

# Run all tests — Rust first (fast, catches compute bugs early), then Swift
test: rust-test swift-test

# Run all linters
lint: rust-lint swift-lint

# Build the macOS app target
macos-build: swift-bindings
	xcodebuild build \
		-project Profundum/Profundum.xcodeproj \
		-scheme Profundum \
		-destination 'platform=macOS' \
		-quiet

# Single pre-PR gate (Steps 1–4 + 6; run `make mutants` alone afterward if core/ changed)
check: lint test macos-build security version-check

# Verify XCFramework integrity
verify:
	./scripts/verify-xcframework.sh

# Remove all build artifacts
clean:
	cd core && cargo clean
	rm -rf apple/DivelogCore/DivelogComputeFFI.xcframework
	rm -rf apple/DivelogCore/.build

# ──────────────────────────────────────────────────────────────
# iPhone deploy (build + install + launch, no Xcode GUI)
# ──────────────────────────────────────────────────────────────

# Auto-detect the first connected device; override with: make iphone DEVICE=<udid>
# Matches both CoreDevice UUIDs (Xcode <= 26) and hardware UDIDs (Xcode 27+)
DEVICE ?= $(shell xcrun devicectl list devices 2>/dev/null | grep -E 'connected' | grep -Ev 'simulated' | grep -Eo '[0-9A-F]{8}-([0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}|[0-9A-F]{16})' | head -1)
DEVICE_BUILD_DIR := build/device
APP_PATH := $(DEVICE_BUILD_DIR)/Build/Products/Debug-iphoneos/Profundum.app
BUNDLE_ID := azlucis.Profundum

# Build, install, and launch on the connected iPhone
iphone: iphone-install iphone-launch

# Build the app for the connected device (rebuilds xcframework if Rust changed)
iphone-build: swift-bindings
	@test -n "$(DEVICE)" || { echo "error: no connected device found (xcrun devicectl list devices)"; exit 1; }
	xcodebuild build \
		-project Profundum/Profundum.xcodeproj \
		-scheme Profundum \
		-destination 'platform=iOS,id=$(DEVICE)' \
		-derivedDataPath $(DEVICE_BUILD_DIR) \
		-allowProvisioningUpdates \
		-allowProvisioningDeviceRegistration \
		-quiet

# Install the built app onto the device
iphone-install: iphone-build
	xcrun devicectl device install app --device $(DEVICE) $(APP_PATH)

# Launch the installed app on the device
iphone-launch:
	@test -n "$(DEVICE)" || { echo "error: no connected device found (xcrun devicectl list devices)"; exit 1; }
	xcrun devicectl device process launch --device $(DEVICE) $(BUNDLE_ID)

# ──────────────────────────────────────────────────────────────
# Security & mutation testing
# ──────────────────────────────────────────────────────────────

# Run all security checks (cargo audit + cargo deny)
security: audit deny

# Check Rust dependencies for known vulnerabilities (RustSec advisory DB)
audit:
	cd core && cargo audit

# Check license compliance, advisories, and dependency bans
deny:
	cd core && cargo deny check

# Mutation testing on the Rust compute core.
#
# Default: incremental — only mutants on lines changed under core/ relative to
# MUTANTS_BASE (default: main, falling back to origin/main), including
# uncommitted work. Typically seconds to a few minutes. Skips entirely when
# core/ is unchanged.
#   make mutants               incremental (per-PR validation step)
#   make mutants FULL=1        whole crate (~45 min; also run weekly in CI, see
#                              .github/workflows/mutants.yml)
#   make mutants MUTANTS_BASE=origin/main MUTANTS_JOBS=2
# MUTANTS_JOBS defaults to 1 (cargo-mutants' own default): each parallel job
# rebuilds the UniFFI scaffolding and the memory cost adds up locally (PRO-52).
MUTANTS_BASE ?= main
MUTANTS_JOBS ?= 1
MUTANTS_ARGS = --timeout 60 --jobs $(MUTANTS_JOBS) --cargo-arg=--locked
mutants:
	@if [ "$(FULL)" = "1" ]; then \
	  cd core && cargo mutants $(MUTANTS_ARGS); \
	elif [ -n "$(FULL)" ]; then \
	  echo "mutants: FULL must be 1 or unset (got '$(FULL)')"; exit 2; \
	else \
	  base="$(MUTANTS_BASE)"; \
	  git rev-parse --verify --quiet "$$base^{commit}" >/dev/null \
	    || { base="origin/$(MUTANTS_BASE)"; git rev-parse --verify --quiet "$$base^{commit}" >/dev/null; } \
	    || { echo "mutants: neither '$(MUTANTS_BASE)' nor 'origin/$(MUTANTS_BASE)' found; set MUTANTS_BASE or use FULL=1"; exit 1; }; \
	  git -C core diff --relative --merge-base "$$base" -- . > core/mutants.diff; \
	  if [ ! -s core/mutants.diff ]; then \
	    echo "mutants: no changes under core/ since $$base; nothing to mutate (FULL=1 for whole crate)"; \
	    rm -f core/mutants.diff; \
	  else \
	    echo "mutants: incremental run against $$base"; \
	    cd core && cargo mutants $(MUTANTS_ARGS) --in-diff mutants.diff; \
	    status=$$?; rm -f mutants.diff; exit $$status; \
	  fi; \
	fi

# ──────────────────────────────────────────────────────────────
# Coverage
# ──────────────────────────────────────────────────────────────

# Rust coverage via cargo-llvm-cov (install: cargo install cargo-llvm-cov)
rust-coverage:
	mkdir -p coverage
	cd core && cargo llvm-cov --lcov --output-path ../coverage/rust-lcov.info

# Swift coverage via swift test + xcrun llvm-cov
swift-coverage: swift-bindings
	mkdir -p coverage
	cd apple/DivelogCore && swift test --enable-code-coverage
	@PROF=$$(find apple/DivelogCore/.build -name 'DivelogCorePackageTests.xctest' -type d)/Contents/MacOS/DivelogCorePackageTests; \
	PROFDATA=$$(find apple/DivelogCore/.build -name 'default.profdata' -type f | head -1); \
	xcrun llvm-cov export -format=lcov -instr-profile "$$PROFDATA" "$$PROF" \
		-ignore-filename-regex='(Tests/|Generated/|\.build/)' > coverage/swift-lcov.info

# Generate both coverage reports (lcov)
coverage: rust-coverage swift-coverage
	@echo "Coverage reports in coverage/"

# Generate HTML reports for local viewing
coverage-report: coverage
	cd core && cargo llvm-cov --html --output-dir ../coverage/rust-html
	@echo "Rust HTML: coverage/rust-html/index.html"

# ──────────────────────────────────────────────────────────────
# Versioning (single version for the whole monorepo)
# ──────────────────────────────────────────────────────────────

# Check that VERSION file, Cargo.toml, and Xcode project are in sync
version-check:
	./scripts/check-version.sh

# Sync VERSION file to all manifests. Optionally: make version-sync V=0.2.0
version-sync:
	./scripts/sync-version.sh $(V)

# ──────────────────────────────────────────────────────────────
# Help
# ──────────────────────────────────────────────────────────────
help:
	@echo "Divelog Monorepo"
	@echo ""
	@echo "Build targets:"
	@echo "  make all                        Build xcframework + Swift package"
	@echo "  make xcframework                Build Rust → DivelogComputeFFI.xcframework"
	@echo "  make swift-bindings             Regenerate UniFFI Swift bindings"
	@echo "  make swift-build                Build DivelogCore Swift package"
	@echo "  make libdivecomputer-xcframework Build libdivecomputer → XCFramework"
	@echo ""
	@echo "Device deploy:"
	@echo "  make iphone                     Build + install + launch on connected iPhone"
	@echo "  make iphone-build               Build only (device binary in build/device/)"
	@echo "  make iphone-install             Build + install (no launch)"
	@echo "  make iphone DEVICE=<udid>       Target a specific device"
	@echo ""
	@echo "Test targets:"
	@echo "  make test                       Run all tests (Rust + Swift)"
	@echo "  make rust-test                  Run Rust compute core tests"
	@echo "  make swift-test                 Run Swift package tests"
	@echo ""
	@echo "Quality targets:"
	@echo "  make lint                       Run all linters (Rust + Swift)"
	@echo "  make rust-lint                  Run Rust linters (cargo fmt, clippy)"
	@echo "  make swift-lint                 Run SwiftLint on Swift sources"
	@echo "  make verify                     Verify XCFramework integrity"
	@echo ""
	@echo "Security & mutation testing:"
	@echo "  make security                   Run all security checks (audit + deny)"
	@echo "  make audit                      Check deps for known vulnerabilities"
	@echo "  make deny                       Check license compliance + advisories"
	@echo "  make mutants                    Mutation-test Rust lines changed vs main (FULL=1 for whole crate)"
	@echo ""
	@echo "Coverage:"
	@echo "  make coverage                   Generate lcov reports (Rust + Swift)"
	@echo "  make rust-coverage              Rust coverage only (cargo-llvm-cov)"
	@echo "  make swift-coverage             Swift coverage only (llvm-cov export)"
	@echo "  make coverage-report            Generate HTML coverage reports"
	@echo ""
	@echo "Versioning:"
	@echo "  make version-check              Verify all manifests match VERSION"
	@echo "  make version-sync               Sync VERSION to all manifests"
	@echo "  make version-sync V=0.2.0       Set new version and sync"
	@echo ""
	@echo "Maintenance:"
	@echo "  make clean                      Remove all build artifacts"
