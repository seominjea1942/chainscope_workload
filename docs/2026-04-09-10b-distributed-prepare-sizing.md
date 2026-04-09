# 10B Distributed Prepare Sizing Guide

Date: 2026-04-09

This document gives an operator-ready sizing plan for a large synthetic prepare
run targeting:

- `token_count = 100000`
- `pool_count = 130000`
- total rows around `10B`

It supplements the scalable prepare flow described in:

- `README.md`
- `docs/command-reference.md`
- `sysbench_dex_loadgen/CONFIGURATION.md`

## 1. Scope and Assumptions

This plan assumes:

- pure synthetic seeding, or an external catalog smaller than the configured minimums
- `token_embedding_mode=synthetic`
- the target database can handle concurrent large batch inserts
- the goal is approximately `10B` total rows, not an exact mathematical constant after every derived table refresh

Important:

- `token-count` and `pool-count` are direct targets only without `--catalog-path`
- with `--catalog-path`, they become minimum targets
- the sizing below is for the phased flow:
  1. `phase=bootstrap`
  2. `phase=shard-prepare`
  3. `phase=materialize`

## 2. Recommended Target Parameters

Recommended baseline configuration:

| Parameter | Value | Notes |
|---|---:|---|
| `profile` | `validation` | Use as the base profile, then override scale explicitly |
| `token-count` | `100000` | Static token universe |
| `pool-count` | `130000` | Static pool universe |
| `hot-pool-count` | `3250` | Derived as `round(pool_count * 0.025)` |
| `warm-pool-count` | `19500` | Derived as `round(pool_count * 0.15)` |
| `swap-count` | `8874449987` | Chosen so the whole dataset lands near `10B` rows |
| `wallet-count` | `500000` | Conservative ceiling for derived wallet profiles |
| `event-count` | `1000000` | Large enough for demos without dominating total rows |
| `history-hours` | `720` | 30-day history |
| `candle-interval-min` | `5` | Produces meaningful candle density without overwhelming `price_history` |
| `insert-batch-size` | `50000` | Matches the previously recorded large-load optimization |
| `token-embedding-mode` | `synthetic` | Avoid provider latency and bootstrap complexity |
| `schema-mode` | `live` | Use on TiDB Cloud or vector-capable TiDB |

If you want a rounder number for `swap-count`, `8875000000` is also acceptable.
It lands slightly above `10B`, not materially different for capacity planning.

## 3. Why These Numbers Land Near 10B

At this scale, total row count is dominated by:

- `swap_transactions`
- `price_history`

The approximate formula is:

```text
total_rows
  ≈ swap_count
  + pool_count * (history_hours * 60 / candle_interval_min)
  + 2 * token_count
  + 5 * pool_count
  + wallet_count
  + event_count
  + small auxiliary tables
```

Using the recommended configuration:

- `tokens = 100000`
- `token_safety = 100000`
- `pools = 130000`
- `pattern_embeddings = 130000`
- `pool_stats_live = 130000`
- `pattern_shape_embeddings = 130000`
- `pool_snapshots = 130000`
- `wallet_profiles <= 500000`
- `defi_events = 1000000`
- `price_history = 130000 * (720 * 60 / 5) = 1,123,200,000`
- `swap_transactions = 8,874,449,987`

This yields a total row count very close to `10,000,000,000`.

## 4. Recommended Distributed Topology

Recommended topology:

- `1` bootstrap pod
- `32` shard-prepare pods
- `1` materialize pod

Use one shared `run-id` for the whole run, for example:

```text
prepare-100k-130k-10b-30d-5m
```

Use:

- `shard-count=32`
- `shard-id=0..31`

Why `32` shards:

- it keeps each shard large enough to amortize connection and setup overhead
- it avoids pushing each shard into the half-billion-row range
- it is easier to schedule than `48` or `64` pods on smaller clusters

Per-shard load at `32` shards is roughly:

| Table | Rows per shard |
|---|---:|
| `swap_transactions` | `277,326,562` to `277,326,563` |
| `price_history` | about `35,100,000` |
| Total fact rows | about `312,426,562` |

Alternative shard counts:

| `shard-count` | Approx total fact rows per shard | When to use |
|---|---:|---|
| `16` | `~624.9M` | Only if each pod can sustain very high throughput and long runtime |
| `24` | `~416.6M` | Reasonable if the cluster cannot schedule 32 pods |
| `32` | `~312.4M` | Recommended default |
| `48` | `~208.3M` | Better wall-clock time if the database tolerates more concurrent loaders |
| `64` | `~156.2M` | Fastest shard stage, but highest concurrency pressure |

## 5. Pod Sizing

### 5.1 Bootstrap pod

Recommended starting point:

- CPU: `8 vCPU`
- Memory: `16 GiB`

Why:

- bootstrap writes only the static universe and vector companion tables
- the row count is much smaller than the fact-loading stage
- the main pressure is SQL generation and large multi-row inserts, not huge scans

### 5.2 Shard-prepare pod

Recommended starting point:

- CPU request: `8`
- CPU limit: `8-16`
- Memory request: `16 GiB`
- Memory limit: `16-32 GiB`

Conservative configuration:

- CPU: `16 vCPU`
- Memory: `32 GiB`

Why:

- shard-prepare is insert-heavy
- the main cost is batching and sending large `price_history` and `swap_transactions` inserts
- memory pressure is moderate compared with the current materialize implementation

### 5.3 Ephemeral storage

Recommended starting point:

- ephemeral storage: `10-20 GiB` per pod

This is mainly for:

- logs
- temp files
- wrapper SSL staging on macOS-style flows

### 5.4 Materialize pod

Current recommendation:

- do not assume the current materialize implementation is 10B-safe

More detail is in the blocker section below.

## 6. Runtime Estimate

The only recorded large-run reference currently in the repository is:

- [docs/2026-03-26-tidbcloud-prepare-report.md](./2026-03-26-tidbcloud-prepare-report.md)

That run loaded about `13.7M` rows in roughly `19m16s`, which is about
`11.4k rows/s` end-to-end on a single worker path. This is useful only as a
rough calibration point, not as a guarantee.

Using that as an order-of-magnitude baseline, a `32`-shard prepare run lands in
this approximate range:

| Per-shard effective throughput | Approx shard runtime |
|---|---:|
| `8k rows/s` | `~10.9h` |
| `10k rows/s` | `~8.7h` |
| `12k rows/s` | `~7.2h` |

Overall wall-clock estimate:

- bootstrap: `20-60 min`
- shard-prepare with `32` pods: `7-11 h`
- materialize: currently blocked at true 10B scale by implementation limits

If the database can absorb higher concurrent write throughput, `48` or `64`
shards can reduce the shard stage to roughly `4-7 h`, but only if the target
cluster stays stable under the added concurrency.

## 7. Storage Estimate

Using the table-size ratios recorded in
[docs/2026-03-26-tidbcloud-prepare-report.md](./2026-03-26-tidbcloud-prepare-report.md):

- `swap_transactions`: about `138.7 bytes/row`
- `price_history`: about `159.3 bytes/row`

For the recommended 10B plan:

- `swap_transactions`: about `1.12 TiB`
- `price_history`: about `0.16 TiB`
- combined fact-table estimate: about `1.28 TiB`

This does not include:

- replicas
- compaction overhead
- transient write amplification
- other tables and indexes

Plan for more than the raw `1.28 TiB` footprint.

## 8. Command Templates

### 8.1 Common arguments

```bash
COMMON_ARGS=(
  --profile=validation
  --token-count=100000
  --pool-count=130000
  --hot-pool-count=3250
  --warm-pool-count=19500
  --swap-count=8874449987
  --wallet-count=500000
  --event-count=1000000
  --history-hours=720
  --candle-interval-min=5
  --insert-batch-size=50000
  --token-embedding-mode=synthetic
  --schema-mode=live
)
```

### 8.2 Bootstrap

Run once:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  "${COMMON_ARGS[@]}" \
  --phase=bootstrap
```

### 8.3 Shard prepare

Run in `32` pods with `SHARD_ID=0..31`:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  "${COMMON_ARGS[@]}" \
  --phase=shard-prepare \
  --run-id=prepare-100k-130k-10b-30d-5m \
  --shard-count=32 \
  --shard-id="$SHARD_ID"
```

### 8.4 Materialize

The nominal command is:

```bash
./sysbench_dex_loadgen/run.sh seed \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  "${COMMON_ARGS[@]}" \
  --phase=materialize \
  --run-id=prepare-100k-130k-10b-30d-5m
```

However, see the next section before treating this as production-ready at 10B.

## 9. Current Blocker: Materialize Is Not 10B-Safe Yet

The current implementation can scale `bootstrap` and `shard-prepare`, but the
present `materialize` path is not suitable for a true 10B run.

Why:

- `materialize.lua` calls `db_snapshot.capture(con)`
- `db_snapshot.capture()` reads all rows from:
  - `tokens`
  - `pools`
  - `price_history`
  - `swap_transactions`
- `vector_tables.seed_dynamic()` then rebuilds `pattern_shape_embeddings` from
  the in-memory `price_history` snapshot
- `derive.seed_wallet_profiles()` also groups over the full
  `swap_transactions` table

At 10B scale, that means the blocker is not just pod size. The implementation
shape itself must change.

Practical conclusion:

- `bootstrap`: feasible with the sizing above
- `shard-prepare`: feasible with the sizing above
- `materialize`: requires redesign before it can be trusted at 10B

## 10. Recommended Next Step

If the immediate goal is a 10B-class rehearsal, the recommended sequence is:

1. validate `bootstrap` with the target static scale
2. validate `shard-prepare` with a smaller shard count and reduced `swap-count`
3. confirm the database can absorb the intended concurrency
4. redesign `materialize` to use SQL-native aggregation or streaming reads
5. only then run the full 10B end-to-end prepare

Until step 4 is done, treat this document as a sizing guide for the scalable
parts of the pipeline, not as proof that the existing end-to-end implementation
can complete a 10B prepare unchanged.
