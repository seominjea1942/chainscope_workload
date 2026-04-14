# Chainscope Workload Command Reference

This document explains the operator-facing commands in this repository, what each command or flag does, and how to use them with concrete examples.

## Command Map

| Command | What it does | Example |
|---|---|---|
| `python3 snapshot_builder/build_snapshot.py --help` | Show snapshot builder CLI help | `python3 snapshot_builder/build_snapshot.py --help` |
| `python3 snapshot_builder/build_snapshot.py ...` | Build an offline Solana DEX catalog snapshot | `python3 snapshot_builder/build_snapshot.py --output-dir snapshot_builder/output --seed-config /tmp/chainscope-seeds.json --allow-jupiter-miss` |
| `./sysbench_dex_loadgen/run.sh --help` | Show wrapper usage for `seed` and `live` | `./sysbench_dex_loadgen/run.sh --help` |
| `./sysbench_dex_loadgen/run.sh seed ...` | Seed schema and historical data | `./sysbench_dex_loadgen/run.sh seed --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny` |
| `./sysbench_dex_loadgen/run.sh live ...` | Run the scheduled HTAP live workload | `./sysbench_dex_loadgen/run.sh live --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --threads=2 --time=60` |
| `sysbench sysbench_dex_loadgen/prepare_full.lua help` | Show repo-defined seed options | `sysbench sysbench_dex_loadgen/prepare_full.lua help` |
| `sysbench sysbench_dex_loadgen/run_live.lua help` | Show repo-defined live options | `sysbench sysbench_dex_loadgen/run_live.lua help` |

## 1. Snapshot Builder

Base command:

```bash
python3 snapshot_builder/build_snapshot.py [options]
```

Purpose:

- fetch token metadata from Jupiter
- discover pools from DexScreener
- normalize the results
- emit a stable `distilled/` contract for `sysbench_dex_loadgen`

Environment variables used by the code:

| Variable | What it does | Example |
|---|---|---|
| `JUPITER_BASE_URL` | Override the Jupiter API base URL. Default in code: `https://lite-api.jup.ag` | `export JUPITER_BASE_URL="https://lite-api.jup.ag"` |
| `JUPITER_API_KEY` | Optional API key sent as `x-api-key` to Jupiter | `export JUPITER_API_KEY="your-api-key"` |
| `DEXSCREENER_BASE_URL` | Override the DexScreener API base URL | `export DEXSCREENER_BASE_URL="https://api.dexscreener.com"` |

### Snapshot Builder Flags

| Flag | What it does | Example |
|---|---|---|
| `--output-dir` | Choose where `raw/`, `normalized/`, and `distilled/` are written | `--output-dir snapshot_builder/output` |
| `--seed-config` | Point to the seed token JSON file used for discovery | `--seed-config /tmp/chainscope-seeds.json` |
| `--max-depth` | Control how many DexScreener frontier-expansion rounds run after the initial seed fetch | `--max-depth 2` |
| `--min-liquidity-usd` | Keep only pools whose liquidity meets this threshold | `--min-liquidity-usd 10000` |
| `--min-volume-24h-usd` | Keep only pools whose 24h volume meets this threshold | `--min-volume-24h-usd 5000` |
| `--request-timeout-s` | Set the per-request timeout for HTTP calls | `--request-timeout-s 20` |
| `--max-retries` | Set how many retries to attempt after a failed HTTP call | `--max-retries 2` |
| `--fixture-jupiter` | Read Jupiter data from a local JSON fixture instead of the network | `--fixture-jupiter /tmp/jupiter_tokens.json` |
| `--fixture-dexscreener` | Read DexScreener data from a JSON file or fixture directory | `--fixture-dexscreener /tmp/dexscreener_pairs` |
| `--allow-jupiter-miss` | Continue with DexScreener-only data if Jupiter metadata fetches fail | `--allow-jupiter-miss` |
| `--snapshot-at` | Override the snapshot timestamp for deterministic output | `--snapshot-at 2026-03-30T12:00:00Z` |

### Snapshot Builder Example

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

python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config /tmp/chainscope-seeds.json \
  --max-depth 1 \
  --min-liquidity-usd 10000 \
  --min-volume-24h-usd 5000 \
  --request-timeout-s 20 \
  --max-retries 2 \
  --allow-jupiter-miss
```

Expected output layers:

- `snapshot_builder/output/raw/`
- `snapshot_builder/output/normalized/`
- `snapshot_builder/output/distilled/`

Stable downstream contract:

- `snapshot_builder/output/distilled/catalog_tokens.json`
- `snapshot_builder/output/distilled/catalog_pools.json`
- `snapshot_builder/output/distilled/manifest.json`

### Seed Config Format

The snapshot builder expects an address-first JSON object:

```json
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
```

Current repository note:

- the default `snapshot_builder/config/seeds.json` path is referenced by code, but that file is not committed in this checkout
- pass `--seed-config` explicitly

## 2. Sysbench Wrapper

Base command:

```bash
./sysbench_dex_loadgen/run.sh <mode> [sysbench args]
```

Purpose:

- give operators a short command for the two main runtime modes
- avoid typing `prepare_full.lua` or `run_live.lua` every time
- auto-inject a large `--events` fallback for `live` mode

### Wrapper Modes

| Mode | What it does | Example |
|---|---|---|
| `seed` | Run `sysbench_dex_loadgen/prepare_full.lua` and append `run` automatically | `./sysbench_dex_loadgen/run.sh seed --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --schema-mode=portable` |
| `live` | Run `sysbench_dex_loadgen/run_live.lua` and append `run` automatically | `./sysbench_dex_loadgen/run.sh live --mysql-host=127.0.0.1 --mysql-port=4000 --mysql-user=root --mysql-db=chainscope_demo --profile=tiny --threads=2 --time=60` |
| `--help` or `help` | Print wrapper usage | `./sysbench_dex_loadgen/run.sh --help` |

Important behavior:

- `live` injects `--events=1000000` when you do not pass `--events`
- `seed` does not add extra behavior beyond delegating to `prepare_full.lua`

### Wrapper Examples

Seed with the wrapper:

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

Run live traffic with the wrapper:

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

## 3. Direct Seed Command

Base command:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua [sysbench args] run
```

Purpose:

- create the schema
- seed the token, pool, history, wallet, event, vector-companion, and auxiliary tables
- optionally import a distilled external catalog before synthetic expansion

### Repo-Defined Seed Flags

These options come from `sysbench_dex_loadgen/lib/config.lua`.

| Flag | What it does | Example |
|---|---|---|
| `--phase` | Select which prepare phase to run: `bootstrap`, `shard-prepare`, or `materialize` | `--phase=bootstrap` |
| `--resume-from` | Resume a shard-prepare run from a later stage. Supported value: `swaps` | `--resume-from=swaps` |
| `--profile` | Pick a built-in scale preset such as `tiny`, `demo`, `target`, or `large` | `--profile=tiny` |
| `--token-count` | Set the token target for synthetic seeding | `--token-count=64` |
| `--pool-count` | Set the pool target for synthetic seeding | `--pool-count=96` |
| `--swap-count` | Set how many historical swaps are created during prepare | `--swap-count=20000` |
| `--wallet-count` | Set the derived wallet profile target | `--wallet-count=2000` |
| `--event-count` | Set the derived DeFi event target | `--event-count=500` |
| `--history-hours` | Set the history window length in hours | `--history-hours=6` |
| `--candle-interval-min` | Set candle granularity in minutes | `--candle-interval-min=5` |
| `--seed` | Fix the random seed for reproducible runs | `--seed=20260405` |
| `--dry-run` | Print the resolved config without creating schema or data | `--dry-run=on` |
| `--schema-only` | Create tables but skip all data generation | `--schema-only=on` |
| `--schema-mode` | Choose DDL mode: `auto`, `live`, or `portable` | `--schema-mode=portable` |
| `--catalog-path` | Load `manifest.json`, `catalog_tokens.json`, and `catalog_pools.json` from a distilled snapshot | `--catalog-path=snapshot_builder/output/distilled` |
| `--run-id` | Name one multi-phase prepare run so shard writers and materialization refer to the same run | `--run-id=validation-demo` |
| `--shard-count` | Set the total shard count for distributed prepare | `--shard-count=2` |
| `--shard-id` | Set the current shard id for a shard writer | `--shard-id=0` |
| `--insert-batch-size` | Set the seed insert batch size | `--insert-batch-size=500` |
| `--live-batch-size` | Set the write batch size used later by live mode | `--live-batch-size=100` |
| `--hot-pool-count` | Reserve the hottest pools for dense demo-oriented coverage | `--hot-pool-count=200` |
| `--warm-pool-count` | Reserve the next tier of pools for medium coverage | `--warm-pool-count=1200` |
| `--hot-pool-ratio` | Control what fraction of pools behave like hot markets | `--hot-pool-ratio=0.18` |
| `--top-pool-volume-share` | Control how much volume the hottest pools absorb | `--top-pool-volume-share=0.62` |
| `--new-pool-ratio` | Control how many pools look newly created | `--new-pool-ratio=0.05` |
| `--whale-wallet-ratio` | Control the share of whale-like wallets | `--whale-wallet-ratio=0.02` |
| `--bot-wallet-ratio` | Control the share of bot-like wallets | `--bot-wallet-ratio=0.08` |
| `--event-rate` | Control how often swaps generate derived events | `--event-rate=0.05` |
| `--spike-probability` | Control how often volatility spikes are introduced | `--spike-probability=0.02` |

### Built-In Profiles

| Profile | Token count | Pool count | Swap count | Wallet count | Event count | History hours |
|---|---:|---:|---:|---:|---:|---:|
| `validation` | 5000 | 8000 | 250000 | 25000 | 4000 | 168 |
| `tiny` | 32 | 48 | 5000 | 500 | 100 | 720 |
| `demo` | 128 | 192 | 50000 | 5000 | 1000 | 720 |
| `target` | 256 | 384 | 200000 | 20000 | 5000 | 720 |
| `large` | 512 | 768 | 500000 | 50000 | 10000 | 720 |

### Seed Examples

Inspect the resolved configuration only:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --history-hours=6 \
  --dry-run=on \
  run
```

Create schema only:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable \
  --schema-only=on \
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

Validation bootstrap for the scalable flow:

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

Shard writer for a shared target database:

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

Final materialization:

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

### `schema-mode` Explained

| Mode | What it does | Example |
|---|---|---|
| `auto` | Detect whether the target TiDB build supports vector DDL; fall back to portable mode when it does not | `--schema-mode=auto` |
| `live` | Use the canonical schema, including vector columns and indexes | `--schema-mode=live` |
| `portable` | Rewrite vector columns to JSON, remove vector indexes, and replace `AUTO_RANDOM` with `AUTO_INCREMENT` for compatibility | `--schema-mode=portable` |

## 4. Direct Live Command

Base command:

```bash
sysbench sysbench_dex_loadgen/run_live.lua [sysbench args] run
```

Purpose:

- sustain a `70/30` write/read HTAP-style demo workload
- append recent swap rows at a target rate with rolling retention
- refresh current-interval candle rows for active pools
- bulk upsert `pool_stats_live` and append `defi_events` on fixed intervals
- exercise screener, detail, candle, search, and SQL-style reads

Important note:

- live mode now tries to keep the *actual SQL statement mix* close to the configured `write-ratio`
- `swap_transactions` still uses rolling delete to stay near `~10M` rows

Important runtime rule:

- the database must already contain `tokens` and `pools`
- `run_live.lua` asserts this and fails fast if you skipped the prepare step

### Live Command Examples

Short controlled run:

```bash
sysbench sysbench_dex_loadgen/run_live.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --history-hours=6 \
  --threads=2 \
  --events=32 \
  --time=10 \
  run
```

Time-bounded run through the wrapper:

```bash
./sysbench_dex_loadgen/run.sh live \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --threads=2 \
  --time=60
```

Representative live-shape flags:

| Flag | What it does | Example |
|---|---|---|
| `--live-swap-inserts-per-sec` | Set the target aggregate live swap insert rate | `--live-swap-inserts-per-sec=8` |
| `--live-swap-retention` | Keep roughly this many swap rows before pruning old rows | `--live-swap-retention=10000000` |
| `--live-candle-active-pool-count` | Refresh current-interval candles for this many active pools | `--live-candle-active-pool-count=250` |
| `--live-pool-stats-refresh-interval-sec` | Set the `pool_stats_live` refresh interval | `--live-pool-stats-refresh-interval-sec=30` |
| `--live-event-refresh-interval-sec` | Set the `defi_events` append interval | `--live-event-refresh-interval-sec=60` |
| `--read-candles-weight` | Set the candlestick read weight | `--read-candles-weight=20` |
| `--read-search-weight` | Set the search read weight | `--read-search-weight=10` |

## 5. Common Sysbench/MySQL Flags

These flags are provided by `sysbench` itself, not by this repository, but they are required in real runs.

| Flag | What it does | Example |
|---|---|---|
| `--mysql-host` | Set the database host | `--mysql-host=127.0.0.1` |
| `--mysql-port` | Set the database port | `--mysql-port=4000` |
| `--mysql-user` | Set the database username | `--mysql-user=root` |
| `--mysql-password` | Set the database password | `--mysql-password=''` |
| `--mysql-db` | Set the target database name | `--mysql-db=chainscope_demo` |
| `--threads` | Set worker thread count for live runs | `--threads=2` |
| `--time` | Set the maximum runtime in seconds | `--time=60` |
| `--events` | Set the event cap for a run | `--events=1000` |
| `--report-interval` | Set how often sysbench prints periodic reports | `--report-interval=10` |

## 6. Validation Commands

These scripts are useful when you want to verify command behavior from the repository itself.

| Command | What it checks | Example |
|---|---|---|
| `bash snapshot_builder/tests/test_build_snapshot_help.sh` | Confirms snapshot builder help exposes the expected flags | `bash snapshot_builder/tests/test_build_snapshot_help.sh` |
| `bash snapshot_builder/tests/test_snapshot_to_seed_workflow.sh` | Exercises a snapshot-to-seed workflow with a temporary seed config and a database | `bash snapshot_builder/tests/test_snapshot_to_seed_workflow.sh` |
| `bash sysbench_dex_loadgen/tests/test_prepare_help.sh` | Confirms `prepare_full.lua` help exposes expected repo flags | `bash sysbench_dex_loadgen/tests/test_prepare_help.sh` |
| `bash sysbench_dex_loadgen/tests/test_live_workload.sh` | Confirms live mode appends swaps, advances candles, keeps `pool_stats_live` populated, appends `defi_events`, and avoids duplicate candles | `bash sysbench_dex_loadgen/tests/test_live_workload.sh` |
| `bash sysbench_dex_loadgen/tests/test_end_to_end.sh` | Confirms the repository-level docs and wrapper files exist | `bash sysbench_dex_loadgen/tests/test_end_to_end.sh` |

## 7. Recommended Operator Workflows

### Workflow A: Pure Synthetic Demo Dataset

Use this when you want a simple local setup without importing an external catalog.

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --schema-mode=portable

./sysbench_dex_loadgen/run.sh live \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=tiny \
  --threads=2 \
  --time=60
```

### Workflow B: Snapshot-Backed Dataset

Use this when you want a more realistic market skeleton before synthetic expansion.

```bash
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config /tmp/chainscope-seeds.json \
  --max-depth 1 \
  --allow-jupiter-miss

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
