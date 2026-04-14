# Sysbench DEX Load Generator

Standalone `sysbench + Lua` tooling for seeding and driving a DEX-like demo dataset.

The current prepare path is aligned to the observed `chainscope` contract for:

- `wallet_profiles`
- millisecond epoch semantics in bigint history columns
- a default historical seed window of about 30 days

## Quick Start

Start a local TiDB test cluster if you do not already have one:

```bash
tiup playground --db 1 --pd 1 --kv 1 --without-monitor
```

Seed a demo database with the tiny profile:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable
```

`tiny` now defaults to a 30-day historical window so the generated swap stream looks more like a continuous recent dataset.
For faster local smoke tests, add `--history-hours=6`.

Drive live append traffic against the same dataset:

```bash
./sysbench_dex_loadgen/run.sh live \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable \
  --threads=2 \
  --time=60
```

The `live` wrapper injects a large `--events` value when you do not provide one so `--time`-based runs work reliably with `sysbench 1.0.20` custom Lua scripts.
Use `--schema-mode=live` on vector-capable TiDB builds, `--schema-mode=portable` on local servers without vector support, or keep the default `auto` detection.

The live workload now defaults to a more realistic HTAP shape:

- `70%` write / `30%` read event mix
- `swap_transactions` driven by a target insert rate with rolling retention
- `price_history` refreshed on a fixed interval for the most active pools
- `pool_stats_live` refreshed by bulk upsert without clearing the table first
- `defi_events` appended incrementally instead of being rebuilt
- read-side mix covering screener, pool detail, candles, search, and one heavier SQL-style aggregation

The dispatcher now tries to keep the *actual emitted SQL statement mix* closer to
the configured `write-ratio`, not only the event-selection probability. Rolling
retention for `swap_transactions` is still enforced so the table stays near
`~10M` rows.

Representative live tuning knobs:

- `--live-swap-inserts-per-sec=8`
- `--live-swap-retention=10000000`
- `--live-candle-active-pool-count=250`
- `--live-pool-stats-refresh-interval-sec=30`
- `--live-event-refresh-interval-sec=60`

## Validation Profile and Phased Prepare

The `validation` profile is the first scalable validation profile. It is meant
for quick rehearsals of the new shared-database prepare flow before you scale to
larger datasets.

Typical validation profile shape:

- 5,000 tokens
- 8,000 pools
- 250,000 historical swaps
- 7-day history window with 30-minute candles

The phased prepare flow is:

1. `phase=bootstrap`
2. `phase=shard-prepare`
3. `phase=materialize`

Example bootstrap:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=bootstrap \
  --schema-mode=portable \
  --token-count=5000 \
  --pool-count=8000 \
  run
```

Example shard writer:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=validation-demo \
  --shard-count=2 \
  --shard-id=1 \
  run
```

If a shard fails after `price_history` finishes but during swap insertion,
rerun the same shard with:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=validation-demo \
  --shard-count=2 \
  --shard-id=1 \
  --resume-from=swaps \
  run
```

`--resume-from=swaps` is a stage-level recovery option. It skips
`price_history` and reruns only `swap_transactions` for that shard. It is not
row-level checkpoint resume.

Example final materialization:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=materialize \
  --run-id=validation-demo \
  run
```

## Embedding Modes

`prepare_full.lua` now separates token semantic embeddings from the two deterministic pattern-vector tables:

- `--token-embedding-mode=synthetic`
  - default for local TiUP, CI, and offline smoke tests
  - writes deterministic 1536-d vectors into `tokens.embedding`
- `--token-embedding-mode=provider`
  - calls the helper in `sysbench_dex_loadgen/tools/generate_token_embeddings.py`
  - expects `OPENAI_API_KEY` and uses `--embedding-model` (`text-embedding-3-small` by default)
- `--token-embedding-mode=off`
  - skips token embedding writes entirely

`pattern_embeddings` and `pattern_shape_embeddings` remain deterministic local feature vectors and do not depend on an external model API.

## TiDB Cloud Vector Verification

Use the live-schema verification script against a vector-capable TiDB Cloud database:

```bash
export TIDB_HOST='<tidb-cloud-host>'
export TIDB_PORT=4000
export TIDB_USER='<tidb-cloud-user>'
export TIDB_PASS='<tidb-cloud-password>'
export TIDB_DB='chainscope_vector_verify'
export TIDB_CA='/path/to/ca.pem'

bash sysbench_dex_loadgen/tests/test_vector_live_prepare.sh
```

The script:

- creates the target database if needed
- loads the live schema directly with the MySQL client
- writes a token embedding plus one row in each vector companion table
- checks that the three embedding columns remain native vector types
- verifies the vector tables and token embedding column were populated

Note:

- the current local `sysbench 1.0.20` binary in this repository can seed local TiUP clusters, but fails TLS handshake against the tested TiDB Cloud endpoint with `error 2026: TLS/SSL error: No such file or directory (2)`
- because of that client-library limitation, TiDB Cloud vector verification is performed with the MySQL CLI against the same live schema instead of running `prepare_full.lua` remotely

## External Catalog Workflow

Seed from a distilled snapshot built by `snapshot_builder/`:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --catalog-path=snapshot_builder/output/distilled \
  --schema-mode=portable \
  run
```

When `--catalog-path` is present:

- `manifest.json` is loaded and schema-validated before any insert begins
- all imported tokens and pools are preserved
- `--token-count` and `--pool-count` become minimum targets, not caps
- synthetic rows are added only when imported coverage is below the configured minimum

## What It Seeds

`prepare_full.lua` creates and fills the core schema-v2 tables:

- `tokens`
- `pools`
- `token_safety`
- `price_history`
- `swap_transactions`
- `wallet_profiles`
- `defi_events`
- `pool_stats_live`
- `pattern_embeddings`
- `pattern_shape_embeddings`
- `pool_snapshots`
- `performance_metrics`
- `event_templates`
- `api_cache`

At the end of seeding it prints a validation summary with per-table row counts and orphan checks.

## Time Semantics

Bigint history fields are stored as Unix epoch milliseconds:

- `price_history.timestamp`
- `swap_transactions.timestamp`
- `defi_events.timestamp`
- `api_cache.expires_at`

SQL `timestamp` columns remain SQL timestamps:

- `wallet_profiles.first_seen`
- `wallet_profiles.last_seen`
- `pool_snapshots.snapshot_time`
- `performance_metrics.recorded_at`
- `event_templates.collected_at`
- `pattern_shape_embeddings.updated_at`

If you need a shorter or longer historical window, override `--history-hours` explicitly.

## Profiles

Built-in profiles live in [profiles.lua](./profiles.lua):

- `tiny`: smallest row counts, but still a 30-day history by default
- `demo`: moderate local/demo dataset with the same 30-day history default
- `target`: closer to a realistic benchmark target with the same 30-day history default
- `large`: heavier stress profile with the same 30-day history default

CLI flags override the selected profile. Use:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua --profile=tiny --dry-run=true run
```

to inspect the resolved configuration before writing data.

For quick local checks, common overrides are:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --profile=tiny \
  --history-hours=6 \
  --dry-run=true \
  run
```

## Operator Notes

- Use [CONFIGURATION.md](./CONFIGURATION.md) for the option reference.
- Run `bash snapshot_builder/tests/test_snapshot_to_seed_workflow.sh` for the fixture-backed snapshot-to-seed path.
- Use `bash sysbench_dex_loadgen/tests/test_live_workload.sh` for a playground-backed live smoke test that checks live swap growth, candle advancement, `pool_stats_live` refresh, `defi_events` append behavior, and duplicate-candle protection.
- Use `bash sysbench_dex_loadgen/tests/test_validation_report.sh` to confirm validation output is present.
- Use `bash sysbench_dex_loadgen/tests/test_vector_companion_tables.sh` for local portable vector smoke coverage.
- Use `bash sysbench_dex_loadgen/tests/test_vector_live_prepare.sh` for TiDB Cloud native vector verification.
