# Sysbench DEX Load Generator

Standalone `sysbench + Lua` tooling for seeding and driving a DEX-like demo dataset.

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

## Profiles

Built-in profiles live in [profiles.lua](./profiles.lua):

- `tiny`: fast local smoke tests
- `demo`: moderate local/demo dataset
- `target`: closer to a realistic benchmark target
- `large`: heavier stress profile

CLI flags override the selected profile. Use:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua --profile=tiny --dry-run=true run
```

to inspect the resolved configuration before writing data.

## Operator Notes

- Use [CONFIGURATION.md](./CONFIGURATION.md) for the option reference.
- Run `bash snapshot_builder/tests/test_snapshot_to_seed_workflow.sh` for the fixture-backed snapshot-to-seed path.
- Use `bash sysbench_dex_loadgen/tests/test_live_workload.sh` for a playground-backed live smoke test.
- Use `bash sysbench_dex_loadgen/tests/test_validation_report.sh` to confirm validation output is present.
