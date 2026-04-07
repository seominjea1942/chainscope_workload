# Chainscope Workload

This repository contains two operator-facing tools that work together:

1. `snapshot_builder/` builds an offline Solana DEX catalog snapshot from Jupiter and DexScreener.
2. `sysbench_dex_loadgen/` seeds a TiDB/MySQL-compatible demo schema and can keep it moving with live append traffic.

The current workload is aligned to the observed `chainscope` contract for:

- `wallet_profiles`
- millisecond epoch semantics in bigint history columns
- a default prepare window of about 30 days

## Repository Layout

- `snapshot_builder/`: Python snapshot builder, raw/normalized/distilled artifact pipeline
- `sysbench_dex_loadgen/`: `sysbench + Lua` seed and live workload generator
- `docs/`: design notes, comparison reports, data notes, and the command reference added for this repository

## What Each Main Command Does

| Command | Purpose | Example |
|---|---|---|
| `python3 snapshot_builder/build_snapshot.py` | Build an offline token/pool catalog for later seeding | `python3 snapshot_builder/build_snapshot.py --output-dir snapshot_builder/output --seed-config /tmp/chainscope-seeds.json --max-depth 1 --allow-jupiter-miss` |
| `./sysbench_dex_loadgen/run.sh seed` | Create schema and seed historical/demo data | `./sysbench_dex_loadgen/run.sh seed --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --schema-mode=portable` |
| `./sysbench_dex_loadgen/run.sh live` | Append live-like traffic to an already seeded database | `./sysbench_dex_loadgen/run.sh live --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --threads=2 --time=60` |
| `sysbench sysbench_dex_loadgen/prepare_full.lua` | Direct seed entrypoint without the wrapper | `sysbench sysbench_dex_loadgen/prepare_full.lua --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny run` |
| `sysbench sysbench_dex_loadgen/run_live.lua` | Direct live entrypoint without the wrapper | `sysbench sysbench_dex_loadgen/run_live.lua --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --threads=2 --events=32 --time=10 run` |

More detail for every command and important flag is in [docs/command-reference.md](docs/command-reference.md).

## Prerequisites

- `python3`
- `sysbench`
- A reachable TiDB or MySQL-compatible endpoint
- A MySQL client if you want to run the shell-based validation scripts

## Current Checkout Notes

The code currently assumes a few optional files that are not committed in this checkout:

- `snapshot_builder/config/seeds.json`
- `snapshot_builder/tests/fixtures/...`

That means:

- pass `--seed-config` explicitly when using `snapshot_builder/build_snapshot.py`
- provide your own fixture paths if you want a fully offline fixture-backed snapshot run
- otherwise use live upstream APIs

## Minimal Snapshot Workflow

Create a small seed file first:

```bash
cat >/tmp/chainscope-seeds.json <<'EOF'
{
  "chain_id": "solana",
  "seeds": [
    {
      "symbol": "SOL",
      "address": "So11111111111111111111111111111111111111112",
      "role": "quote",
      "required": true
    }
  ]
}
EOF
```

Then build a snapshot:

```bash
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config /tmp/chainscope-seeds.json \
  --max-depth 1 \
  --min-liquidity-usd 10000 \
  --min-volume-24h-usd 5000 \
  --allow-jupiter-miss
```

The builder writes three layers:

- `snapshot_builder/output/raw/`
- `snapshot_builder/output/normalized/`
- `snapshot_builder/output/distilled/`

Only `distilled/` is the stable contract consumed by the load generator.

## Minimal Seed Workflow

Start a local TiDB playground if needed:

```bash
tiup playground --db 1 --pd 1 --kv 1 --without-monitor
```

Seed a small portable dataset:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable \
  --history-hours=6
```

This creates the schema and fills tables such as:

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

## Minimal Live Workflow

After seeding, append live traffic:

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

`run.sh live` injects `--events=1000000` automatically when you do not provide `--events`, so a time-bounded run can stop on `--time`.

## External Catalog Workflow

If you already built `snapshot_builder/output/distilled`, you can import it during seeding:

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

- `manifest.json` is validated before inserts start
- imported tokens and pools are preserved
- `--token-count` and `--pool-count` become minimum targets instead of hard caps
- synthetic rows are added only when the imported catalog is smaller than the configured minimum

## Scalable Prepare Workflow

For larger demo and benchmark datasets, `prepare_full.lua` now supports a
multi-phase workflow:

- `phase=bootstrap`: create schema, build the expanded token and pool universe,
  and seed the shared static tables
- `phase=shard-prepare`: run one shard writer against a shared target database
  for history, swaps, and other shard-owned dynamic data
- `phase=materialize`: build global derived tables after all shard writers
  finish

Example validation bootstrap using the `validation` profile:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=bootstrap \
  --token-count=5000 \
  --pool-count=8000 \
  --schema-mode=portable \
  run
```

Example shard prepare against the same target database:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=demo-run \
  --shard-count=2 \
  --shard-id=0 \
  run
```

## Common Validation Commands

Use these commands to confirm the main operator paths:

```bash
bash snapshot_builder/tests/test_build_snapshot_help.sh
bash sysbench_dex_loadgen/tests/test_prepare_help.sh
bash snapshot_builder/tests/test_snapshot_to_seed_workflow.sh
bash sysbench_dex_loadgen/tests/test_live_workload.sh
```

## Additional Reading

- [docs/command-reference.md](docs/command-reference.md)
- [snapshot_builder/README.md](snapshot_builder/README.md)
- [sysbench_dex_loadgen/README.md](sysbench_dex_loadgen/README.md)
- [sysbench_dex_loadgen/CONFIGURATION.md](sysbench_dex_loadgen/CONFIGURATION.md)
