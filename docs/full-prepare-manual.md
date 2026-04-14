# Full Prepare Manual

Date: 2026-04-09

This document explains how to run the phased full-prepare workflow in
`sysbench_dex_loadgen`, how `token-count` and `pool-count` are resolved, and
how to scale `shard-prepare` across multiple machines safely.

It is the operator manual for the shared-database flow:

1. `phase=bootstrap`
2. `phase=shard-prepare`
3. `phase=materialize`

Use this together with:

- [docs/2026-04-08-provider-full-prepare-runbook.md](./2026-04-08-provider-full-prepare-runbook.md) for the provider-embedding TiDB Cloud path
- [sysbench_dex_loadgen/CONFIGURATION.md](../sysbench_dex_loadgen/CONFIGURATION.md) for the option reference
- [sysbench_dex_loadgen/README.md](../sysbench_dex_loadgen/README.md) for quick-start examples

## 1. When to Use This Flow

Use the phased flow when any of the following are true:

- you want one shared target database
- you want to split historical prepare across multiple workers
- you want to bootstrap static tables once, then load facts separately
- you want a reproducible `run-id` that can be validated and resumed

If you just need a small one-shot local dataset, you can still run
`prepare_full.lua` without an explicit `--phase`. This manual focuses on the
explicit phased workflow because that is the path used for scaling.

## 2. Mental Model

The three phases do different work:

- `bootstrap`
  Creates schema, seeds shared static tables, and stops.
- `shard-prepare`
  Writes shard-owned historical facts into the same database.
- `materialize`
  Rebuilds derived tables after all shard writers complete.

In practice that means:

- `bootstrap` writes:
  - `tokens`
  - `pools`
  - `token_safety`
  - `pattern_embeddings`
- `shard-prepare` writes:
  - `price_history`
  - `swap_transactions`
  - `prepare_runs`
  - `prepare_shard_progress`
- `materialize` refreshes:
  - `wallet_profiles`
  - `pool_stats_live`
  - `defi_events`
  - `pattern_shape_embeddings`
  - `pool_snapshots`
  - `performance_metrics`
  - `event_templates`
  - `api_cache`

## 3. How `token-count` and `pool-count` Really Work

Configuration resolves in this order:

1. built-in script defaults
2. selected `--profile`
3. explicit CLI flags

That means `--profile=validation --token-count=2000 --pool-count=3000` uses the
`validation` profile for everything else, but overrides tokens and pools to
`2000` and `3000`.

### 3.1 Built-in profiles

Current built-in profiles:

| Profile | token_count | pool_count | swap_count | wallet_count | event_count | history_hours | candle_interval_min |
|---|---:|---:|---:|---:|---:|---:|---:|
| `validation` | 5000 | 8000 | 250000 | 25000 | 4000 | 168 | 30 |
| `tiny` | 32 | 48 | 5000 | 500 | 100 | 720 | 5 |
| `demo` | 128 | 192 | 50000 | 5000 | 1000 | 720 | 5 |
| `target` | 256 | 384 | 200000 | 20000 | 5000 | 720 | 5 |
| `large` | 512 | 768 | 500000 | 50000 | 10000 | 720 | 5 |

### 3.2 Pure synthetic runs

Without `--catalog-path`, `--token-count` and `--pool-count` are direct targets.

Example:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --phase=bootstrap \
  --token-count=2000 \
  --pool-count=3000
```

This bootstraps exactly `2000` tokens and `3000` pools.

### 3.3 External catalog runs

With `--catalog-path`, `--token-count` and `--pool-count` become minimum
targets, not caps.

The rules are:

- if you do not pass `--token-count`, it defaults to `manifest.json` token count
- if you do not pass `--pool-count`, it defaults to `manifest.json` pool count
- imported tokens and pools are always preserved
- synthetic rows are added only when imported coverage is below the configured minimum
- if imported coverage is already above your requested count, the final row count stays at the imported size

Examples:

- catalog has `4` tokens and `3` pools, no explicit overrides:
  final target resolves to `4` tokens and `3` pools
- catalog has `1200` tokens and `1800` pools, plus `--token-count=2000 --pool-count=3000`:
  final target resolves to `2000` tokens and `3000` pools
- catalog has `5000` pools, plus `--pool-count=3000`:
  final result is still `5000` pools, because imported rows are not dropped

### 3.4 Inspect the resolved config before writing data

Use `--dry-run=true` whenever you change scale:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --profile=validation \
  --token-count=2000 \
  --pool-count=3000 \
  --dry-run=true \
  run
```

For an external catalog:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --profile=validation \
  --catalog-path=/absolute/path/to/distilled \
  --token-count=2000 \
  --pool-count=3000 \
  --dry-run=true \
  run
```

### 3.5 Default `hot-pool-count` and `warm-pool-count`

Unless you override them explicitly, they are derived from `pool_count`:

- `hot_pool_count = round(pool_count * 0.025)`, minimum `1`
- `warm_pool_count = round(pool_count * 0.15)`, minimum `0`

If the derived sum would exceed `pool_count`, the resolver shrinks `warm` first
and then `hot`.

Example for `pool_count=3000`:

- `hot_pool_count = 75`
- `warm_pool_count = 450`

If you override them manually, validation requires:

```text
hot_pool_count + warm_pool_count <= pool_count
```

## 4. Prerequisites

Required tools:

- `sysbench`
- `mysql`
- `luajit`
- `python3`

Recommended environment variables:

```bash
export TIDB_HOST='127.0.0.1'
export TIDB_PORT='4000'
export TIDB_USER='root'
export TIDB_PASS=''
export TIDB_DB='chainscope_demo'
```

If you seed from an external distilled catalog:

```bash
export CATALOG_PATH='/absolute/path/to/distilled'
```

If you use provider token embeddings:

```bash
export OPENROUTER_API_KEY='<provider-key>'
# or
# export OPENAI_API_KEY='<provider-key>'
```

## 5. Pick the Right Bootstrap Path

There are two practical bootstrap paths.

### Path A: normal phased prepare

Use this when:

- `token_embedding_mode=synthetic`
- `token_embedding_mode=off`
- local TiDB or a target where `run.sh seed` can complete bootstrap directly

Path A is:

1. clear the database
2. run `phase=bootstrap`
3. run `phase=shard-prepare`
4. run `phase=materialize`

### Path B: schema-only plus manual bootstrap SQL import

Use this when:

- `token_embedding_mode=provider`
- you are following the TiDB Cloud provider path in the runbook
- you want the bootstrap stage generated offline and imported with `mysql`

Path B is:

1. clear the database
2. run `--schema-only=on`
3. generate bootstrap SQL with `luajit`
4. import bootstrap SQL with `mysql`
5. run `phase=shard-prepare`
6. run `phase=materialize`

On the tested macOS plus TiDB Cloud path, Path B is the reliable provider flow.

## 6. Single-Machine Full Prepare

This section shows a complete single-machine run with `2000` tokens and `3000`
pools.

### 6.1 Clear the target database

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  < sysbench_dex_loadgen/tests/drop_all.sql
```

### 6.2 Bootstrap shared static tables

Synthetic example:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=bootstrap \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72 \
  --schema-mode=portable
```

If you use an external catalog, add:

```bash
  --catalog-path="$CATALOG_PATH"
```

### 6.3 Load historical facts

Use a dedicated `run-id`. Even on one machine, keep `shard-count=1`.

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=validation-2000-3000 \
  --shard-count=1 \
  --shard-id=0 \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72 \
  --schema-mode=portable
```

### 6.4 Materialize derived tables

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=materialize \
  --run-id=validation-2000-3000 \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72 \
  --schema-mode=portable
```

`materialize` now avoids loading full `swap_transactions` and
`price_history` snapshots into Lua. The heavy work in this phase is still real,
but it is now primarily database-side aggregation and a streamed historical pass
instead of client-side fact-table materialization.

## 7. Distributed Prepare

This is the important part when you want to scale out historical loading.

### 7.1 Core rules

Distributed prepare means:

- one shared target database
- one bootstrap
- `N` shard writers
- one final materialize

Every shard writer must use:

- the same `run-id`
- the same `shard-count`
- the same profile and scale parameters
- a unique `shard-id` in the range `0..shard-count-1`

Example for `shard-count=4`:

- shard 0 uses `--shard-id=0`
- shard 1 uses `--shard-id=1`
- shard 2 uses `--shard-id=2`
- shard 3 uses `--shard-id=3`

Do not change these values in the middle of a run:

- `profile`
- `shard-count`
- `token-count`
- `pool-count`
- `hot-pool-count`
- `warm-pool-count`
- `swap-count`
- `wallet-count`
- `event-count`
- `history-hours`
- `candle-interval-min`
- `seed`

The loader records the run in `prepare_runs`. If a later shard uses the same
`run-id` but different immutable settings, it fails with a config mismatch.

### 7.2 How pools are partitioned

Pool ownership is deterministic:

```text
home_shard = CRC32(pool_address) % shard_count
```

That means:

- each pool belongs to exactly one shard
- each shard writes `price_history` only for its own pools
- each shard writes only its own fraction of `swap_count`
- the total rows across all shards reach the configured global target

`swap-count` is a total target for the whole run, not per shard.

For example:

- `swap-count=60000`
- `shard-count=4`

Then the shard writers collectively produce about `60000` swaps total, not
`240000`.

### 7.3 Distributed command template

First, run bootstrap once:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=bootstrap \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72
```

Then run one shard writer per worker:

Worker 0:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=validation-2000-3000-dist \
  --shard-count=4 \
  --shard-id=0 \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72
```

Worker 1:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=shard-prepare \
  --run-id=validation-2000-3000-dist \
  --shard-count=4 \
  --shard-id=1 \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72
```

Worker 2 and worker 3 use the same command with `--shard-id=2` and
`--shard-id=3`.

After all shard writers complete, run materialize once:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --profile=validation \
  --phase=materialize \
  --run-id=validation-2000-3000-dist \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72
```

### 7.4 What happens if a shard fails

You can rerun the same shard with the same:

- `run-id`
- `shard-count`
- `shard-id`
- scale parameters

That replay is intended to be idempotent. The repository test suite includes a
replay check that confirms rerunning the same shard does not increase row counts.

Do not:

- rerun with a different `run-id`
- rerun with a different `shard-count`
- rerun with a different `shard-id`
- clear the database while other shard writers are still active

### 7.5 Materialize readiness

`materialize` refuses to run until all shards are marked completed for the same
`run-id`.

If you see:

```text
materialize requires all shard-prepare shards to complete
```

it means at least one shard is still missing or failed.

## 8. Provider-Embedding Full Prepare

If `token_embedding_mode=provider`, follow the provider runbook for the
bootstrap stage:

- [docs/2026-04-08-provider-full-prepare-runbook.md](./2026-04-08-provider-full-prepare-runbook.md)

The important rule is:

- do `schema-only`
- generate bootstrap SQL with `luajit`
- import bootstrap SQL with `mysql`
- then continue with `shard-prepare` and `materialize`

This is especially relevant on the tested macOS plus TiDB Cloud path.

Minimal provider path for `2000` tokens and `3000` pools:

1. Create schema only:

```bash
env -u http_proxy -u https_proxy -u all_proxy \
  ./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --mysql-ssl=on \
  --profile=validation \
  --phase=bootstrap \
  --schema-only=on
```

2. Generate provider bootstrap SQL with the same target counts:

```bash
env CATALOG_PATH="$CATALOG_PATH" SYSBENCH_ROOT="$PWD/sysbench_dex_loadgen/" \
  luajit - <<'LUA' > /tmp/chainscope_provider_bootstrap_2000_3000.sql
package.path = table.concat({
  "sysbench_dex_loadgen/?.lua",
  "sysbench_dex_loadgen/lib/?.lua",
  package.path,
}, ";")

local catalog = require("catalog")
local vector_tables = require("vector_tables")

local cfg = {
  catalog_path = os.getenv("CATALOG_PATH"),
  token_count = 2000,
  pool_count = 3000,
  hot_pool_count = 75,
  warm_pool_count = 450,
  shard_count = 1,
  token_embedding_mode = "provider",
  embedding_model = "text-embedding-3-small",
  embedding_batch_size = 64,
  root = os.getenv("SYSBENCH_ROOT"),
}

local sink = { queries = {} }

function sink:query(sql)
  self.queries[#self.queries + 1] = sql
end

local seeded = catalog.seed(sink, cfg)
local ctx = {
  tokens = seeded.tokens,
  pools = seeded.pools,
  token_embedding_mode = cfg.token_embedding_mode,
  embedding_model = cfg.embedding_model,
  embedding_batch_size = cfg.embedding_batch_size,
  root = cfg.root,
}

vector_tables.seed_static(sink, ctx)

for _, sql in ipairs(sink.queries) do
  io.write(sql)
  io.write(";\n")
end
LUA
```

3. Import the generated SQL:

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  < /tmp/chainscope_provider_bootstrap_2000_3000.sql
```

4. Continue with the normal `shard-prepare` and `materialize` phases from this
manual.

Notes:

- provider mode only affects `tokens.embedding`
- `pattern_embeddings` and `pattern_shape_embeddings` stay deterministic local vectors
- keep `CATALOG_PATH` and `SYSBENCH_ROOT` absolute in provider runs

When using `run.sh` against TiDB Cloud, prefer:

```bash
env -u http_proxy -u https_proxy -u all_proxy \
  ./sysbench_dex_loadgen/run.sh seed ...
```

The wrapper also helps on macOS by staging temporary SSL materials when
`--mysql-ssl=on` is used.

## 9. Verification

### 9.1 Check bootstrap results

After `bootstrap`, these tables should be populated:

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  -Nse "
    SELECT 'tokens', COUNT(*) FROM tokens;
    SELECT 'pools', COUNT(*) FROM pools;
    SELECT 'token_safety', COUNT(*) FROM token_safety;
    SELECT 'pattern_embeddings', COUNT(*) FROM pattern_embeddings;
    SELECT 'price_history', COUNT(*) FROM price_history;
    SELECT 'swap_transactions', COUNT(*) FROM swap_transactions;
  "
```

Expected after pure bootstrap:

- `tokens > 0`
- `pools > 0`
- `token_safety > 0`
- `pattern_embeddings > 0`
- `price_history = 0`
- `swap_transactions = 0`

### 9.2 Check shard progress

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  -Nse "
    SELECT run_id, phase, shard_count FROM prepare_runs;
    SELECT run_id, shard_id, phase, status
    FROM prepare_shard_progress
    ORDER BY run_id, shard_id;
  "
```

For a `4`-shard run, `materialize` should only be attempted after you see four
`completed` rows for `phase='shard-prepare'`.

### 9.3 Check final counts

For a `2000` token, `3000` pool, `60000` swap, `72h`, `30m` run, a reasonable
final verification is:

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  -Nse "
    SELECT 'tokens', COUNT(*) FROM tokens;
    SELECT 'pools', COUNT(*) FROM pools;
    SELECT 'price_history', COUNT(*) FROM price_history;
    SELECT 'swap_transactions', COUNT(*) FROM swap_transactions;
    SELECT 'wallet_profiles', COUNT(*) FROM wallet_profiles;
    SELECT 'pool_stats_live', COUNT(*) FROM pool_stats_live;
    SELECT 'defi_events', COUNT(*) FROM defi_events;
    SELECT 'pattern_shape_embeddings', COUNT(*) FROM pattern_shape_embeddings;
    SELECT 'pool_snapshots', COUNT(*) FROM pool_snapshots;
  "
```

Typical expectations:

- `tokens = 2000`
- `pools = 3000`
- `price_history = 432000`
  - because `72h / 30m = 144` candles per pool
  - `144 * 3000 = 432000`
- `swap_transactions = 60000`
- `pool_stats_live = 3000`
- other derived tables are non-zero

## 10. Common Errors

`run-id is required for phase=shard-prepare`

- add `--run-id=...`

`run-id is required for phase=materialize`

- add `--run-id=...`

`materialize requires all shard-prepare shards to complete`

- one or more shards have not completed
- check `prepare_shard_progress`

`prepare run config mismatch for run-id=...`

- one shard used different immutable settings for the same `run-id`
- compare `profile`, `token-count`, `pool-count`, `swap-count`, `history-hours`, and `shard-count`

`pools table is empty; run bootstrap first`

- bootstrap did not run, or the database was cleared afterward

`swap_transactions table is empty; run shard-prepare first`

- shard writers have not loaded any history yet

## 11. Recommended Operator Workflow

For most runs, use this checklist:

1. decide target scale
2. run `--dry-run=true`
3. clear the target database
4. run bootstrap once
5. run all shard writers with the same `run-id`
6. confirm all shard rows are `completed`
7. run materialize once
8. run row-count and quality verification

If you only change `token-count` and `pool-count`, remember to review:

- derived `hot_pool_count`
- derived `warm_pool_count`
- `swap-count`
- `history-hours`
- `wallet-count`
- `event-count`

Those values usually need to scale with your target size too.
