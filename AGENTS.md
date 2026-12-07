# AGENTS.md

Project guidance for AI coding agents (Zed, OpenCode, Claude Code, Codex) working in this repository.

## Key Constraints

- **Local-first**: No network calls without explicit user action.
- **Privacy-first**: All data stored locally; cloud sync is a future opt-in feature.
- **Stateless Rust**: `core/` has no state and no storage dependencies.
- **Swift-owned storage**: All CRUD operations and schema migrations live in Swift/GRDB.
- **Permissive licensing**: Prefer MIT/Apache-2.0 dependencies; avoid copyleft in `core/`.
- **Locked dependencies**: All `cargo` commands pass `--locked` (`core/Cargo.lock` is committed); dependency changes require `cargo update` and a committed `Cargo.lock` diff.

## Build & Development Commands

Use the root `Makefile` targets rather than ad-hoc commands:

```bash
make setup-hooks       # One-time setup: enable tracked pre-commit & pre-push Git hooks
make rust-test         # Fast Rust compute core tests (cargo test --locked)
make rust-lint         # cargo fmt --check + clippy (-D warnings)
make swift-lint        # SwiftLint strict (.swiftlint.yml)
make lint              # Run both rust-lint and swift-lint
make swift-test        # Rebuild XCFramework + UniFFI bindings if needed, run Swift tests
make test              # Run rust-test then swift-test
make security          # cargo audit + cargo deny check
make mutants           # Incremental mutation testing on core/ diff vs main
make version-check     # Verify VERSION, Cargo.toml, and Xcode MARKETING_VERSION match
make version-sync V=X.Y.Z  # Sync new version across all manifests
make verify            # Check DivelogComputeFFI.xcframework integrity
make coverage          # Generate lcov reports (coverage/rust-lcov.info, coverage/swift-lcov.info)
make coverage-report   # Generate HTML Rust coverage report
make libdivecomputer-xcframework  # Optional: rebuild libdivecomputer XCFramework (BLE only)
make help              # Show all targets (including iphone deploy targets)
```

### CI Pipeline & Versioning
- **Source of truth**: Root `VERSION` file (`make version-sync V=X.Y.Z` updates all manifests).
- **Toolchain**: Pinned in `rust-toolchain.toml` (bump deliberately in its own PR).
- **GitHub Actions (`.github/workflows/ci.yml`)**: Path-filtered `rust-lint`, `rust-test`, `swift-test` (macOS + Codecov thresholds: **95% project**, **90% patch**), `security`[118;1:3u, and `version-check`.
- **Mutation CI (`.github/workflows/mutants.yml`)**: Runs incremental `--in-diff` on PRs touching `core/**`, `rust-toolchain.toml`, or `Makefile`; full-crate run executes weekly (Mon 06:00 UTC) and via `workflow_dispatch`.

## Architecture

### Hybrid Native-First Design
- **Native Frontends (`Profundum/`, `apple/DivelogCore/`, future `apps/`)**: SwiftUI multiplatform UI (iOS + macOS), GRDB SQLite storage (CRUD, queries, migrations 001–017), native `Codable`/`FetchableRecord` models, CoreBluetooth BLE transport, and `libdivecomputer` C protocol parsing.
- **Rust Compute Core (`core/src/`)**: Minimal, stateless computation exposed to Swift via UniFFI (`core/src/divelog_compute.udl`) as `DivelogComputeFFI.xcframework`:
  - `lib.rs` / `error.rs`: UniFFI scaffolding (`uniffi::include_scaffolding!`) and `FormulaError`.
  - `metrics.rs`: `DiveStats` and `SegmentStats` from pure input structs.
  - `buhlmann.rs`: Bühlmann ZHL-16C tissue simulation for SurfGF/GF99.
  - `formula/` (`ast.rs`, `parser.rs`, `evaluator.rs`, `mod.rs`): `nom`-based expression parser and evaluator (`validate`, `validate_with_variables`, `compute`).
  - `deco/` (`mod.rs`, `types.rs`, `buhlmann_engine.rs`, `thalmann_engine.rs`, `thalmann_params.rs`, `profile_generator.rs`, `shared.rs`): Multi-model decompression engine (Bühlmann ZHL-16C + Baker GF, Thalmann EL-DCA XVal-He-9_023, synthetic two-pass dive profile generator).

### UniFFI Boundary (`core/src/divelog_compute.udl`)
```webidl
namespace divelog_compute {
    string? validate_formula(string expression);
    string? validate_formula_with_variables(string expression, sequence<string> available);
    f64 evaluate_formula(string expression, record<string, f64> variables);
    DiveStats compute_dive_stats(DiveInput dive, sequence<SampleInput> samples);
    SegmentStats compute_segment_stats(i32 start_t_sec, i32 end_t_sec, sequence<SampleInput> samples, i32 dive_bottom_end_t, i32 dive_deco_start_t);
    sequence<FunctionInfo> supported_functions();
    DecoSimResult compute_deco_simulation(DecoSimParams params);
    ProfileGenResult generate_dive_profile(ProfileGenParams params);
}
```

### Swift Package Layout (`apple/DivelogCore/Sources/`)
- `Models/`: GRDB records (`Device`, `Dive`, `DiveSample`, `DiveWithSite`, `DiveSourceFingerprint`, `GasMix`, `Site`, `Teammate`, `Equipment`, `Segment`, `Formula`, `Settings`, `PredefinedDiveTag`).
- `Database/`: `DivelogDatabase.swift` (DatabaseQueue + migrations 001–017), `DiveQuery.swift`.
- `Services/`: `DiveService`, `FormulaService`, `ExportService`, `ShearwaterCloudImportService` (multi-computer 120s merge), `DiveComputerImportService`, `DiveDataMapper`, `DiveDownloadService`.
- `DiveComputer/`: `BLETransport`, `IOStreamBridge`, `DCDescriptorList`, `KnownDevices`.
- `RustBridge/`: `DivelogCompute.swift` + `Generated/` (`divelog_compute.swift`, `divelog_computeFFI.h`).

### Data Model & Formula Variables
- **Schema (`schema/schema.sql`)**: Tracks OC/CCR dives (`cns_percent`, `otu`, `setpoint_ppo2`, `ceiling_m`, `gf99`, tags, segments, user formulas). Key indices: `idx_dives_start_time`, `idx_samples_dive`, `idx_dives_depth`, `idx_dives_ccr`, `idx_dives_deco`, `idx_dive_tags_tag`.
- **Dive formula variables**: `max_depth_m`, `avg_depth_m`, `weighted_avg_depth_m`, `max_depth_ft`, `avg_depth_ft`, `weighted_avg_depth_ft`, `bottom_time_sec`, `bottom_time_min`, `total_time_sec`, `total_time_min`, `deco_time_sec`, `deco_time_min`, `deco_obligation_sec`, `deco_obligation_min`, `max_tts_sec`, `max_tts_min`, `cns_percent`, `otu`, `is_ccr`, `deco_required`, `min_temp_c`, `max_temp_c`, `avg_temp_c`, `min_temp_f`, `max_temp_f`, `avg_temp_f`, `gas_switch_count`, `max_ceiling_m`, `max_ceiling_ft`, `max_gf99`, `descent_rate_m_min`, `ascent_rate_m_min`, `bottom_end_t`, `bottom_end_t_min`, `deco_start_t`, `ascent_time_sec`, `ascent_time_min`, `o2_consumed_psi`, `o2_consumed_bar`, `o2_rate_cuft_min`, `o2_rate_l_min`.
- **Segment formula variables**: `start_t_sec`, `end_t_sec`, `duration_sec`, `duration_min`, `max_depth_m`, `avg_depth_m`, `max_depth_ft`, `avg_depth_ft`, `min_temp_c`, `max_temp_c`, `min_temp_f`, `max_temp_f`, `deco_time_sec`, `deco_time_min`, `deco_obligation_sec`, `deco_obligation_min`, `max_tts_sec`, `max_tts_min`, `sample_count`.

## Testing & Validation Standards

- New logic/services require unit tests; bug fixes require a regression test.
- Coverage targets: **95% project** (Rust + Swift), **90% patch** (`cargo install cargo-llvm-cov` for local `make coverage`).
- View-layer wiring is verified via manual QA checklist until UI test infrastructure exists.

### Branch & PR Workflow (Linear MCP)
- **Fetch & claim issue first**: Before creating a branch or editing code, query Linear via the `linear` MCP server (`get_issue`) to read the ticket's full description, acceptance criteria, and sub-issues, then move the issue status to **In Progress**.
- **Branch naming**: Create one branch per Linear issue named `dev/<ticket>` using the lowercase issue key only (e.g., `dev/pro-70`), never Linear's auto-generated slug. If resuming an existing `dev/<ticket>` branch, look up the matching `PRO-*` issue in Linear first to verify context.
- **Commits & PR creation**: The agent commits locally with clear messages; the user pushes the branch (`git push`). Once pushed, the agent opens the PR with `[PRO-<num>]` in the title, summarizes verification results, and attaches the PR URL as a comment or link on the Linear issue.
- **Post-PR review**: After opening the PR, complete Steps 3–4 (`/review-pr` self-review + independent cross-model review) before marking the Linear issue **In Review**.

### Mandatory Pre-PR Validation Suite
Run Steps 1–2 locally **before opening a PR** (for fast intermediate Rust edits, iterate with `make rust-lint && make rust-test`):

| Step | Command | Notes |
|------|---------|-------|
| 1. Pre-PR Gate | `make check` | Runs `lint`, `test` (Rust + Swift + XCFramework), `macos-build`, `security` (`audit` + `deny`), and `version-check`. |
| 2. Mutation testing | `make mutants` | Incremental `--in-diff` vs `main` (skips automatically if `core/` is unchanged). **Never run `FULL=1` as a PR step** (~45 min). **Run alone** (never in parallel with `make check`). Inspect `core/mutants.out/missed.txt` for survivors rather than dumping raw logs. |

Run Steps 3–4 **after opening the PR**:

| Step | Action | Notes |
|------|--------|-------|
| 3. Self-review | Run `/review-pr` skill | Structured review against project checklist |
| 4. Second-opinion review | Run an independent review using a different model family (e.g., `openai/gpt-6.2-sol` when authoring with Claude, or `anthropic/claude-opus-5.5` when authoring with GPT) | Spawn a review subagent or secondary thread to audit the PR diff for bugs, edge cases, and regressions |

All 4 steps are mandatory. Do not skip any step.

## Project Roadmap

- **Completed (Phases 1–8)**: Hybrid Rust/Swift architecture, GRDB storage & batch APIs, Shearwater Cloud & `libdivecomputer` BLE import with multi-computer merge, multiplatform SwiftUI app (iOS + macOS), Swift Charts with scrub-to-inspect, VoiceOver accessibility, UniFFI build automation, and expanded import test coverage.
- **In progress / next**: Dive editing polish, export/share UI, formula management UI, and multi-platform expansion (`apps/` for Android/Kotlin, Web/TypeScript, Windows/Desktop).

