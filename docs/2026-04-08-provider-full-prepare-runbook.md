# Provider Full Prepare Runbook

Date: 2026-04-08

This runbook records the practical, reproducible path for running the full
`prepare` flow with `token_embedding_mode=provider` against a TiDB Cloud target.

It is based on the path that completed successfully from this repository on a
MacBook Pro with:

- `bootstrap` done by exporting SQL and importing with the `mysql` CLI
- `shard-prepare` and `materialize` done with `sysbench_dex_loadgen/run.sh`
- provider token embeddings enabled through `OPENROUTER_API_KEY`

Important scope notes:

- provider embeddings only apply to `tokens.embedding`
- `pattern_embeddings` and `pattern_shape_embeddings` remain deterministic local vectors
- imported catalog rows keep their original addresses, names, symbols, and categories
- synthetic rows are only used to fill the gap up to the configured minimum counts

## 1. Prerequisites

Required tools:

- `mysql`
- `luajit`
- `python3`
- this repository checked out locally

Required environment:

- one of:
  - `OPENROUTER_API_KEY`
  - `OPENAI_API_KEY`
- absolute `catalog` path

Example shell setup:

```bash
export TIDB_HOST='<tidb-cloud-host>'
export TIDB_PORT='4000'
export TIDB_USER='<tidb-cloud-user>'
export TIDB_PASS='<tidb-cloud-password>'
export TIDB_DB='chainscope_demo'

export CATALOG_PATH='/absolute/path/to/snapshot_builder/output/chainscope-starter-live-20260401/distilled_strict'
export SYSBENCH_ROOT='/absolute/path/to/chainscope_workload/sysbench_dex_loadgen/'

# Either one works. OPENROUTER_API_KEY is used first when both exist.
export OPENROUTER_API_KEY='<provider-key>'
# export OPENAI_API_KEY='<provider-key>'
```

Repository root:

```bash
cd /absolute/path/to/chainscope_workload
```

## 2. Clear the Database

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  < sysbench_dex_loadgen/tests/drop_all.sql
```

## 3. Recreate Schema Only

Use the `run.sh` wrapper so the current macOS `sysbench` TLS workaround is applied.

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

Quick check:

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  -Nse "SHOW TABLES;"
```

## 4. Generate Provider Bootstrap SQL

This step reuses the repository generator logic:

- `catalog.seed()` for `tokens`, `pools`, `token_safety`
- `vector_tables.seed_static()` for:
  - provider-backed `tokens.embedding`
  - deterministic `pattern_embeddings`

The result is a temporary SQL file that can be imported with `mysql`.

Example for the validation profile shape:

- `token_count=5000`
- `pool_count=8000`
- `hot_pool_count=200`
- `warm_pool_count=1200`

```bash
env CATALOG_PATH="$CATALOG_PATH" SYSBENCH_ROOT="$SYSBENCH_ROOT" \
  luajit - <<'LUA' > /tmp/chainscope_provider_bootstrap_5000_8000.sql
package.path = table.concat({
  "sysbench_dex_loadgen/?.lua",
  "sysbench_dex_loadgen/lib/?.lua",
  package.path,
}, ";")

local catalog = require("catalog")
local vector_tables = require("vector_tables")

local cfg = {
  catalog_path = os.getenv("CATALOG_PATH"),
  token_count = 5000,
  pool_count = 8000,
  hot_pool_count = 200,
  warm_pool_count = 1200,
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

Sanity checks:

```bash
wc -c /tmp/chainscope_provider_bootstrap_5000_8000.sql

python3 - <<'PY'
from pathlib import Path
text = Path('/tmp/chainscope_provider_bootstrap_5000_8000.sql').read_text(encoding='utf-8', errors='replace')
print('token_embedding_updates=', text.count('UPDATE tokens SET embedding = '))
print('has_imported_sol=', 'So11111111111111111111111111111111111111112' in text)
PY
```

Expected:

- `token_embedding_updates=5000`
- imported catalog token addresses are present

## 5. Import Bootstrap SQL

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  < /tmp/chainscope_provider_bootstrap_5000_8000.sql
```

Bootstrap verification:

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
    SELECT 'token_embedding_non_null', COUNT(*) FROM tokens WHERE embedding IS NOT NULL;
  "
```

Expected for the validation profile:

- `tokens = 5000`
- `pools = 8000`
- `token_safety = 5000`
- `pattern_embeddings = 8000`
- `token_embedding_non_null = 5000`

## 6. Run History Phase

Use a dedicated `run-id` and keep `shard-count=1` if you are running from a
single machine.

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
  --phase=shard-prepare \
  --run-id=validation-5000-8000-provider \
  --shard-count=1 \
  --shard-id=0 \
  --token-count=5000 \
  --pool-count=8000
```

History verification:

```bash
mysql --comments \
  -u "$TIDB_USER" \
  -h "$TIDB_HOST" \
  -P "$TIDB_PORT" \
  -p"$TIDB_PASS" \
  -D "$TIDB_DB" \
  -Nse "
    SELECT 'price_history', COUNT(*) FROM price_history;
    SELECT 'swap_transactions', COUNT(*) FROM swap_transactions;
    SELECT run_id, shard_id, phase, status
    FROM prepare_shard_progress
    WHERE run_id='validation-5000-8000-provider';
  "
```

Expected:

- `price_history = 2688000`
- `swap_transactions = 250000`
- shard status is `completed`

## 7. Run Materialize Phase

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
  --phase=materialize \
  --run-id=validation-5000-8000-provider \
  --token-count=5000 \
  --pool-count=8000
```

This phase refreshes:

- `wallet_profiles`
- `pool_stats_live`
- `defi_events`
- `pattern_shape_embeddings`
- `pool_snapshots`
- `performance_metrics`
- `event_templates`
- `api_cache`

## 8. Final Verification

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
    SELECT 'token_embedding_non_null', COUNT(*) FROM tokens WHERE embedding IS NOT NULL;
    SELECT 'price_history', COUNT(*) FROM price_history;
    SELECT 'swap_transactions', COUNT(*) FROM swap_transactions;
    SELECT 'wallet_profiles', COUNT(*) FROM wallet_profiles;
    SELECT 'pool_stats_live', COUNT(*) FROM pool_stats_live;
    SELECT 'defi_events', COUNT(*) FROM defi_events;
    SELECT 'pattern_shape_embeddings', COUNT(*) FROM pattern_shape_embeddings;
    SELECT 'pool_snapshots', COUNT(*) FROM pool_snapshots;
    SELECT 'performance_metrics', COUNT(*) FROM performance_metrics;
    SELECT 'event_templates', COUNT(*) FROM event_templates;
    SELECT 'api_cache', COUNT(*) FROM api_cache;
  "
```

Expected validation-profile counts:

- `tokens = 5000`
- `pools = 8000`
- `token_safety = 5000`
- `pattern_embeddings = 8000`
- `token_embedding_non_null = 5000`
- `price_history = 2688000`
- `swap_transactions = 250000`
- `wallet_profiles = 25000`
- `pool_stats_live = 8000`
- `defi_events = 4000`
- `pattern_shape_embeddings = 8000`
- `pool_snapshots = 8000`
- `performance_metrics = 6`
- `event_templates = 4`
- `api_cache = 3`

## 9. Optional Provider Sanity Check

To confirm the stored token embedding is not the local synthetic embedding for
the same token:

```bash
python3 - <<'PY'
import hashlib, json, os, subprocess, tempfile

query = (
    "SELECT address, name, symbol, embedding "
    "FROM tokens "
    "WHERE created_at <> '2026-04-01 15:39:00' "
    "ORDER BY created_at LIMIT 1;"
)

row = subprocess.check_output([
    'mysql', '--comments',
    '-u', os.environ['TIDB_USER'],
    '-h', os.environ['TIDB_HOST'],
    '-P', os.environ['TIDB_PORT'],
    '-p' + os.environ['TIDB_PASS'],
    '-D', os.environ['TIDB_DB'],
    '-Nse', query,
], text=True).strip().split('\t')

address, name, symbol, db_embedding = row

fd, path = tempfile.mkstemp(suffix='.json')
os.close(fd)
with open(path, 'w', encoding='utf-8') as handle:
    json.dump([{'address': address, 'name': name, 'symbol': symbol}], handle)

synthetic_json = subprocess.check_output([
    'python3',
    'sysbench_dex_loadgen/tools/generate_token_embeddings.py',
    '--mode=synthetic',
    '--input-file=' + path,
], text=True)
os.remove(path)

synthetic_embedding = json.loads(synthetic_json)[0]['embedding']

print('sample_address=', address)
print('provider_vs_synthetic_equal=', db_embedding == synthetic_embedding)
print('db_embedding_sha256=', hashlib.sha256(db_embedding.encode()).hexdigest()[:16])
print('synthetic_embedding_sha256=', hashlib.sha256(synthetic_embedding.encode()).hexdigest()[:16])
PY
```

Expected:

- `provider_vs_synthetic_equal = False`

## 10. Known Operational Notes

1. On the tested macOS environment, `schema-only`, `shard-prepare`, and `materialize`
   work through `run.sh`, but the most reliable provider bootstrap path is:
   - generate SQL with `luajit`
   - import it with `mysql`

2. Keep `CATALOG_PATH` and `SYSBENCH_ROOT` absolute.
   The provider helper runs through a temp path and relative paths are fragile.

3. For TiDB Cloud, always use the wrapper:

```bash
env -u http_proxy -u https_proxy -u all_proxy ./sysbench_dex_loadgen/run.sh ...
```

4. The provider stage is not the main bottleneck at validation scale.
   The slowest stage is usually the large bootstrap SQL import and then the
   historical fact load.

5. If you need to rerun:
   - re-run `drop_all.sql`
   - re-run `schema-only`
   - regenerate bootstrap SQL
   - re-import
   - rerun `shard-prepare`
   - rerun `materialize`
