# Chainscope Workload Data Quality Alignment Design

## Purpose

Align the `chainscope_workload` prepare output with the schema and data expectations used by `web3_dex_scanner`, so future regenerated datasets stop failing internal integration checks.

## User Requirements

### Users and Goals
- Primary user: an internal engineer linking `web3_dex_scanner` to a generated demo dataset.
- Primary goal: the generated database should work with the existing app without code changes and should not trigger the issues raised in `docs/data_requirements.md`.
- Secondary goal: the workload should remain reproducible so future re-seeds avoid the same regressions.

### Primary Scenarios
- Run the workload prepare flow and connect `web3_dex_scanner` to the generated database.
- Use the existing wallet, pool, event, and similarity features without schema breakage or obviously bad demo data.
- Validate the logic locally with a small TiUP dataset, then validate native vector behavior on TiDB Cloud.

### Edge Cases and Failure Paths
- `wallet_profiles` is present but missing columns required by the app.
- vector columns fall back to JSON in places where the target environment and app messaging expect native `VECTOR(N)`.
- `pool_stats_live` covers only a narrow subset of pools, making many pools appear to have missing stats.
- `defi_events` reaches the target row count but collapses onto a tiny set of pools, wallets, descriptions, and event types.
- event values are syntactically inserted but semantically invalid, such as empty event types caused by enum drift.

### Constraints and Success Criteria
- `docs/ref_schemas.sql` is the target contract; the workload should move toward it rather than lower that target.
- `web3_dex_scanner` must not be modified to accommodate the generated data.
- Local TiUP validation is sufficient for logic and quality gates.
- TiDB Cloud validation is required for native vector DDL and vector writes.
- The outcome must include a clear issue-to-fix verification note for internal handoff.

### Out of Scope
- Directly repairing the colleague's existing `chainscope` database.
- Rebuilding `web3_dex_scanner` features or changing its query semantics.
- Perfect reproduction of real-world active-pool distributions.
- Exact parity with production-scale data volumes during the first validation pass.

### Open Questions or Assumptions
- Assumption: synthetic token embeddings are acceptable for local and CI validation as long as the target TiDB Cloud path supports provider-backed embeddings.
- Assumption: internal consistency and integration safety matter more than tightly modeling real-world active-pool distributions.

## Current Problems

The current workload has three classes of drift.

### 1. Contract Drift

- `docs/ref_schemas.sql` already includes the wallet profile columns that the app expects.
- `sysbench_dex_loadgen/schema.sql` and `sysbench_dex_loadgen/lib/derive.lua` still use older field names and narrower derived payloads.
- portable schema rendering converts vector columns to JSON for local compatibility, but the project currently lacks a strong boundary between "portable runtime fallback" and "target schema contract."

### 2. Derived Data Drift

- `wallet_profiles` is derived from `swap_transactions`, but the current derivation only fills a partial subset of fields.
- `pool_stats_live` is derived only from recent swaps, so it naturally omits pools with no recent activity.
- `defi_events` is currently built from a narrow candidate set, then globally sorted and truncated, which over-concentrates rows on a few large pools.

### 3. Demo Quality Drift

- The current event feed is repetitive and low-diversity.
- Event types do not cover the full product-facing vocabulary.
- The existing generation path can create invalid event_type values when workload output and target enum definitions drift.

## Design Principles

### 1. One Target Contract

`docs/ref_schemas.sql` becomes the canonical target contract for the generated database. "Correct" means the generated data shape and semantics match that contract closely enough for `web3_dex_scanner` to consume it unchanged.

### 2. Separate Target Semantics From Runtime Portability

Portable mode is a runtime fallback, not an alternate contract. It may transform unsupported features such as vector columns for local TiUP validation, but it must not redefine what the workload is trying to produce.

### 3. Prefer Internal Consistency Over Real-World Activity Fidelity

The generator does not need to reproduce a realistic active-pool distribution. It does need to avoid obvious contradictions across tables and avoid outputs that look broken in internal demos.

### 4. Re-seed Safety Over One-Off Repair

The design should fix the generation pipeline and validation checks so repeated prepares stop regressing, rather than manually patching one database instance.

## Recommended Architecture

## Canonical Schema Layer

- Keep `docs/ref_schemas.sql` as the reference schema definition.
- Keep `sysbench_dex_loadgen/schema.sql` as the executable prepare schema, but align its columns, enums, and vector semantics to the reference contract.
- Keep `sysbench_dex_loadgen/lib/schema.lua` responsible only for environment-specific rendering such as vector-to-JSON fallback in portable mode.
- Add explicit validation that detects schema drift in the workload-owned executable schema before data seeding starts.

This makes the contract explicit:

- `ref_schemas.sql` defines the target
- `schema.sql` implements the target on vector-capable environments
- `render_portable()` only adapts the target for local execution constraints

## Embedding Strategy

Treat the three embedding families separately.

### `tokens.embedding`

- Target meaning: semantic token embedding stored as `VECTOR(1536)`.
- Generation stage: included in `prepare_full.lua` after token rows exist.
- Modes:
  - `provider`: batch requests to the configured embedding provider and writes true 1536-dimensional vectors.
  - `synthetic`: deterministic local vectors used only for local validation and offline runs.
- Default behavior:
  - local TiUP and CI use `synthetic`
  - TiDB Cloud validation can use `provider`

### `pattern_embeddings`

- Target meaning: deterministic 32-dimensional behavior vectors derived from pool metrics.
- Generation stage: built during prepare after pools and derived pool statistics are ready.
- No external model dependency is required.

### `pattern_shape_embeddings`

- Target meaning: deterministic 32-dimensional shape vectors derived from price history and OHLCV characteristics.
- Generation stage: built during prepare after `price_history` exists.
- No external model dependency is required.

### Validation Rule

JSON embeddings are acceptable only in portable mode. The target TiDB Cloud workflow must create and populate native `VECTOR(1536)` and `VECTOR(32)` columns.

## Derived Table Design

### `wallet_profiles`

Generate `wallet_profiles` directly from `swap_transactions`, but align the output contract to what `web3_dex_scanner` actually uses:

- `trade_count`
- `buy_count`
- `sell_count`
- `total_volume`
- `pools_traded`
- `avg_trade_size`
- `first_seen`
- `last_seen`
- `label`

Design rules:

- Compute all quantitative fields first, then derive `label` from those complete aggregates.
- Use the target column names and units from the reference schema.
- Remove workload-local primary reliance on `total_volume_usd`; the canonical field is `total_volume`.
- Keep label assignment deterministic so repeated runs over the same seed data stay stable.

### `pool_stats_live`

Treat `pool_stats_live` as a query-facing aggregate table, not a pure mock and not a strict "only currently active pools" table.

Design rules:

- Use `pools` as the full pool universe.
- Left join or merge in 24-hour swap aggregates.
- Always emit one row per pool.
- Pools with no qualifying recent swaps should still receive a row with zero-valued counts and a current `updated_at`.
- The table should remain consistent with `swap_transactions`, but it does not need to mimic real-world active-pool sparsity.

This solves the integration problem:

- "0 activity" is acceptable
- "missing stats row" looks like broken data

### `defi_events`

Replace the current narrow candidate selection with a mixed derived-feed model.

Design rules:

- Generate events from multiple controlled sources:
  - large swaps
  - smart-money wallet activity
  - ordinary swaps selected for feed coverage
  - new pools
  - liquidity-add and liquidity-remove style events derived from pool liquidity deltas or synthetic liquidity actions
- Cover the full event vocabulary expected by the target enum:
  - `swap`
  - `whale`
  - `large_trade`
  - `smart_money`
  - `liquidity_add`
  - `liquidity_remove`
  - `new_pool`
- Avoid global top-N concentration by enforcing both:
  - per-pool contribution caps for the latest window
  - per-type quota or weighted allocation
- Build `description` from structured templates with controlled variation rather than raw duplication.
- Add repeat suppression on recent windows so consecutive rows do not share the same pool, wallet, amount, and description pattern.

This intentionally weakens correlation to real-world active pools, because internal integration quality matters more than modeling true market hotness.

## Validation Design

The workload should stop treating validation as row-count smoke tests only. Validation must add issue-oriented checks.

### Contract Checks

- required columns exist for `wallet_profiles`
- `defi_events.event_type` values are always in the target enum and never empty
- vector companion tables exist in portable and live schema modes with the expected column names

### Coverage Checks

- `pool_stats_live` row count matches `pools` row count
- `pattern_embeddings` and `pattern_shape_embeddings` cover all or nearly all pools
- `tokens.embedding` fill rate is reported explicitly

### Diversity Checks

- `defi_events` must exceed minimum distinct counts for:
  - pools
  - wallets
  - descriptions
  - event types
- latest-window event repetition must stay below a configured threshold

### Consistency Checks

- event pools must exist in `pools`
- wallet profile rows must correspond to real swap wallets
- pool stats counts must be zero or positive and align with the selected 24-hour aggregation model

## Verification Environments

### Local TiUP Validation

Use a small dataset to validate:

- schema creation in portable mode
- prepare completion
- wallet profile compatibility
- pool stats full coverage
- event diversity thresholds
- deterministic synthetic embedding behavior

Local TiUP is not responsible for proving native vector DDL.

### TiDB Cloud Validation

Use a disposable database under the provided TiDB Cloud cluster to validate:

- `VECTOR(1536)` and `VECTOR(32)` DDL creation
- token embedding writes in provider mode or target-mode synthetic fallback
- pattern vector writes on native vector columns
- end-to-end prepare completion against a vector-capable target

## Deliverables

The implementation should produce:

- aligned workload schema and derivation code
- stronger validation scripts for contract and diversity issues
- documented local and TiDB Cloud validation commands
- a short issue-to-verification note mapping each colleague-reported problem to the new checks that prevent it

## Non-Goals Reconfirmed

- No direct repair of the colleague's `chainscope` database
- No required changes to `web3_dex_scanner`
- No promise that active-pool distributions mirror real on-chain behavior
- No requirement to use external embedding APIs during local-only validation
