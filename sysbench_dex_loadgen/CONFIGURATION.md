# Configuration Guide

## Precedence

Configuration resolves in this order:

1. Built-in script defaults
2. Selected `--profile`
3. Explicit CLI flags

`--profile` is required in practice because it sets the intended dataset scale. `tiny` is the default profile.

## Profiles

| Profile | token_count | pool_count | swap_count | wallet_count | event_count | history_hours | candle_interval_min |
|---|---:|---:|---:|---:|---:|---:|---:|
| `validation` | 5000 | 8000 | 250000 | 25000 | 4000 | 168 | 30 |
| `tiny` | 32 | 48 | 5000 | 500 | 100 | 720 | 5 |
| `demo` | 128 | 192 | 50000 | 5000 | 1000 | 720 | 5 |
| `target` | 256 | 384 | 200000 | 20000 | 5000 | 720 | 5 |
| `large` | 512 | 768 | 500000 | 50000 | 10000 | 720 | 5 |

All built-in profiles now default to a 30-day historical window.
Use `--history-hours` when you want a shorter local smoke-test run.

## Common Seed Options

| Flag | Default | Meaning |
|---|---|---|
| `--phase` | `bootstrap` | Execution phase: `bootstrap`, `shard-prepare`, or `materialize` |
| `--profile` | `tiny` | Built-in scale preset |
| `--token-count` | profile value | Token rows to seed |
| `--pool-count` | profile value | Pool rows to seed |
| `--swap-count` | profile value | Historical swap rows to seed |
| `--wallet-count` | profile value | Max derived wallet profiles |
| `--event-count` | profile value | Max derived DeFi events |
| `--history-hours` | profile value | Historical candle window |
| `--candle-interval-min` | profile value | Candle granularity in minutes |
| `--catalog-path` | unset | Distilled external catalog directory produced by `snapshot_builder/` |
| `--run-id` | unset | Prepare run identifier for multi-phase workflows |
| `--shard-count` | `1` | Total shard count for distributed prepare |
| `--shard-id` | `0` | Current shard index for distributed prepare |
| `--insert-batch-size` | `500` | Batch size for seed inserts |
| `--hot-pool-count` | `200` | Number of hot pools reserved for dense demo coverage |
| `--warm-pool-count` | `1200` | Number of warm pools reserved for medium coverage |
| `--seed` | `0` | Fixed RNG seed. `0` uses current time |
| `--dry-run` | `false` | Print resolved config without writing data |
| `--schema-only` | `false` | Create schema only and skip data generation |
| `--schema-mode` | `auto` | DDL mode: `auto`, `live`, or `portable` |

When `--catalog-path` is set, `--token-count` and `--pool-count` are treated as minimum targets.
Use `portable` when the server cannot create `VECTOR` columns locally. Use `live` when validating against the canonical schema on vector-capable TiDB builds.

## Phased Shared-Database Prepare

The scalable dataset flow uses three explicit phases:

1. `phase=bootstrap`
2. `phase=shard-prepare`
3. `phase=materialize`

Use `phase=bootstrap` to create schema and shared static tables. Use
`phase=shard-prepare` on multiple machines, each with its own `--shard-id`, to
write dynamic shard-owned facts into the same target database. Use
`phase=materialize` once after shard writers complete to refresh global derived
tables.

Example shard writer command:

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
  --shard-id=0 \
  run
```

## Timestamp Semantics

The workload now treats bigint history fields as Unix epoch milliseconds:

- `price_history.timestamp`
- `swap_transactions.timestamp`
- `defi_events.timestamp`
- `api_cache.expires_at`

Derived SQL `timestamp` columns are still written as SQL timestamps:

- `wallet_profiles.first_seen`
- `wallet_profiles.last_seen`
- `pool_snapshots.snapshot_time`
- `performance_metrics.recorded_at`
- `event_templates.collected_at`
- `pattern_shape_embeddings.updated_at`

## Live Workload Options

| Flag | Default | Meaning |
|---|---|---|
| `--live-batch-size` | `100` | Target live write batch size |
| `--threads` | sysbench default | Concurrent workload threads |
| `--events` | sysbench default | Total live events to execute |
| `--time` | sysbench default | Upper bound in seconds |

For direct `sysbench ... run_live.lua` usage, pass `--events` explicitly. The wrapper script adds a large fallback `--events` value when omitted so `--time` can act as the stopping condition.

## Examples

Seed a tiny dataset with an override:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable \
  --history-hours=6 \
  --swap-count=20000 \
  run
```

Seed from a distilled external catalog:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --catalog-path=snapshot_builder/output/distilled \
  --schema-mode=portable \
  --token-count=64 \
  --pool-count=96 \
  run
```

Run live traffic for one minute through the wrapper:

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
