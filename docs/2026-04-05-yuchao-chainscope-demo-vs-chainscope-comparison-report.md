# `yuchao_chainscope_demo` vs `chainscope` Comparison Report

## Context

- Comparison date: 2026-04-05
- Target databases:
  - `yuchao_chainscope_demo`
  - `chainscope`
- Scope:
  - DDL comparison
  - index comparison
  - table-level row count comparison
  - selected data distribution and time-range comparison
- Method:
  - read-only inspection using `SHOW TABLES`, `SHOW CREATE TABLE`, `information_schema`, and `SELECT` aggregation queries

## Executive Summary

The two databases share the same overall table set, but they do not represent the same dataset state.

At a high level:

- The table inventory is the same across both databases.
- The DDL is effectively identical for 13 out of 14 tables.
- `wallet_profiles` is the only table with a material schema divergence.
- The data population level is very different across several tables.
- Some columns use different value semantics even when the column name is the same, most notably `swap_transactions.timestamp`.

The practical conclusion is:

- `yuchao_chainscope_demo` looks like a batch-seeded or demo-oriented dataset with broader derived-table coverage.
- `chainscope` looks like a more continuously updated operational dataset with stronger live time-series coverage in some areas, but with multiple downstream tables missing or only partially populated.

## Table Inventory

Both databases contain the same 14 tables:

- `api_cache`
- `defi_events`
- `event_templates`
- `pattern_embeddings`
- `pattern_shape_embeddings`
- `performance_metrics`
- `pool_snapshots`
- `pool_stats_live`
- `pools`
- `price_history`
- `swap_transactions`
- `token_safety`
- `tokens`
- `wallet_profiles`

## DDL Comparison

### Summary

- 13 tables have matching column definitions and matching index definitions.
- `wallet_profiles` is the only table with a meaningful DDL difference.

### `wallet_profiles` Schema Difference

In `yuchao_chainscope_demo`, `wallet_profiles` is defined as a richer behavioral profile table:

- [FIXING] `label` is an enum: `('whale','smart_money','active_trader','bot','retail')`
- `total_volume` is `decimal(20,2)`
- additional columns exist:
  - `buy_count`
  - `sell_count`
  - `pools_traded`
  - `avg_trade_size`
- `first_seen` and `last_seen` are stored as `bigint`
- there is an additional index:
  - `idx_label`

In `chainscope`, `wallet_profiles` is defined as a simpler profile table:

- `label` is `varchar(128)`
- `total_volume_usd` is `double`
- `first_seen` and `last_seen` are `timestamp`
- the behavioral columns listed above do not exist
- `idx_label` does not exist

### Impact Of The DDL Difference

- Application compatibility risk:
  - Any query, API, or ETL job that expects `buy_count`, `sell_count`, `pools_traded`, or `avg_trade_size` will work on `yuchao_chainscope_demo` but fail on `chainscope`.
- Type and precision drift:
  - `decimal(20,2)` and `double` do not behave the same for aggregation, sorting, and reproducibility. Financial rollups can produce slightly different answers.
- Label semantics drift:
  - The enum in `yuchao_chainscope_demo` constrains values to a fixed taxonomy, while `varchar(128)` in `chainscope` allows free-form labels. Downstream dashboards and grouping logic can silently diverge.
- Time semantics drift:
  - `bigint` and `timestamp` require different client handling. Consumers cannot safely reuse the same parsing logic across both databases.
- Query performance risk:
  - The missing `idx_label` in `chainscope` means label-based filtering or segmentation queries may degrade in performance.

## Index Comparison

Outside `wallet_profiles`, the index layout matches across both databases.

The only index difference found is:

- `yuchao_chainscope_demo.wallet_profiles` has `idx_label`
- `chainscope.wallet_profiles` does not

### Impact

- Queries like `WHERE label = ...` or `GROUP BY label` can become more expensive on `chainscope`.
- If label-based profile browsing becomes a hot path, `chainscope` may need a schema change or query rewrite.

## Row Count Comparison

The following table uses direct `COUNT(*)` results captured during the comparison.

| Table | `yuchao_chainscope_demo` | `chainscope` | Observation |
| --- | ---: | ---: | --- |
| `api_cache` | 3 | 113 | `chainscope` has a larger cache footprint |
| `defi_events` | 500,000 | 55,367 | demo DB has much more event data |
| `event_templates` | 4 | 520 | `chainscope` stores many more template rows |
| `pattern_embeddings` | 2,292 | 2,285 | near parity, but not identical |
| `pattern_shape_embeddings` | 2,292 | 534 | demo DB is much more complete |
| `performance_metrics` | 6 | 104,924 | very different data model and cadence |
| `pool_snapshots` | 2,292 | 0 | fully present in demo DB, absent in `chainscope` |
| `pool_stats_live` | 2,292 | 719 | demo DB is more complete |
| `pools` | 2,292 | 2,335 | `chainscope` has 43 extra pools |
| `price_history` | 3,300,480 | 0 | fully present in demo DB, absent in `chainscope` |
| `swap_transactions` | 10,000,000 | 566,273 | demo DB has a much larger transaction corpus |
| `token_safety` | 1,558 | 747 | demo DB has broader safety coverage |
| `tokens` | 1,558 | 1,558 | token set size matches |
| `wallet_profiles` | 30,000 | 0 | populated only in demo DB |

### Impact Of The Row Count Differences

- Feature completeness:
  - Any feature depending on `price_history`, `pool_snapshots`, or `wallet_profiles` cannot be treated as production-ready against `chainscope` because those tables are empty there.
- Demo and analytics stability:
  - `yuchao_chainscope_demo` is better suited for demos and broad analytical testing because more downstream and derived tables are already populated.
- Live operations realism:
  - `chainscope` appears more live in some operational areas, but less complete as an end-to-end analytical dataset.
- Validation risk:
  - A query that works on one database may still be logically invalid on the other simply because the required table is empty or only partially populated.

## Entity Set Differences

### `tokens`

- Both databases contain 1,558 tokens.
- The `tokens.address` set matched exactly.

### Impact

- Token-level joins are stable across both databases.
- Token coverage is not the main source of divergence.

### `pools`

- `yuchao_chainscope_demo`: 2,292 rows
- `chainscope`: 2,335 rows
- Pool address comparison showed:
  - 0 pool addresses only in `yuchao_chainscope_demo`
  - 43 pool addresses only in `chainscope`

### Impact

- `chainscope` contains a slightly broader live pool universe.
- Pool-driven reports such as top liquidity, new pool discovery, and coverage metrics will not line up exactly across the two databases.

### `pattern_embeddings`

- `yuchao_chainscope_demo`: 2,292 rows
- `chainscope`: 2,285 rows
- Pool address comparison showed:
  - 41 pool addresses only in `yuchao_chainscope_demo`
  - 34 pool addresses only in `chainscope`

### Impact

- Even when row counts are close, the represented pool set is not the same.
- Similarity search, recommendation, and embedding-based ranking can produce different answers because the underlying embedding universe differs.

## Distribution Differences

### `pools.dex` Distribution

The overall DEX mix is similar, but not identical.

Examples:

- `Raydium`: 376 vs 380
- `Meteora`: 353 vs 379
- `Orca`: 316 vs 325
- `Pumpswap`: 85 vs 89

### Impact

- Aggregate market-share style charts will look directionally similar, but not identical.
- Small shifts in DEX counts can affect top-N lists and benchmark comparisons.

### `defi_events` Distribution

`yuchao_chainscope_demo` is dominated by:

- `smart_money`
- `liquidity_add`
- `new_pool`

`chainscope` is dominated by:

- `swap`
- `large_trade`

### Impact

- Event feeds and alerting logic will tell a different story in each database.
- If the product expects a narrative around wallet intelligence and liquidity activity, `yuchao_chainscope_demo` fits better.
- If the product expects a narrative around transaction activity, `chainscope` is closer to that shape.

### `pattern_shape_embeddings` Source Distribution

`yuchao_chainscope_demo`:

- all 2,292 rows come from `sysbench`
- `candle_count` is always 1,440

`chainscope`:

- 483 rows from `tidb_swaps`
- 51 rows from `geckoterminal`
- `candle_count` ranges from 8 to 726 and from 8 to 48 depending on source

### Impact

- `yuchao_chainscope_demo` has a far more uniform and complete embedding input set.
- `chainscope` contains partial, heterogeneous source coverage.
- Any model or ranking system relying on shape embeddings will be more stable and explainable in the demo DB, but more reflective of incomplete live ingestion in `chainscope`.

### `token_safety` Distribution

`yuchao_chainscope_demo`:

- 1,558 rows
- risk buckets:
  - `50-79`: 896
  - `0-49`: 662
- verified tokens observed: 414

`chainscope`:

- 747 rows
- risk buckets:
  - `0-49`: 399
  - `50-79`: 348
- verified tokens observed: 0

### Impact

- Safety and trust-oriented features will behave differently.
- A UI that expects verified-token badges will show meaningfully richer output in `yuchao_chainscope_demo`.
- Risk-score coverage in `chainscope` is only partial, so safety analytics may under-report or misrepresent the broader token universe.

## Time Range And Semantics Differences

### `swap_transactions.timestamp`

This is one of the most important differences in the dataset.

In `yuchao_chainscope_demo`:

- `timestamp` behaves like a 10-digit Unix epoch in seconds
- observed range:
  - min: `1775065980`
  - max: `1775152379`
- equivalent local time range:
  - 2026-04-02 01:53:00 CST
  - 2026-04-03 01:52:59 CST

In `chainscope`:

- `timestamp` behaves like a 13-digit Unix epoch in milliseconds
- observed range:
  - min: `1771816559126`
  - max: `1775165785704`
- equivalent local time range:
  - 2026-02-23 11:15:59 CST
  - 2026-04-03 05:36:25 CST

### Impact

- This is a semantic incompatibility, not just a value-range difference.
- Any shared query that assumes one time unit will be wrong on the other database.
- Time-based filtering, bucketing, retention logic, and visualization can produce silent errors if the client does not normalize units first.

### `defi_events` Time Range

`yuchao_chainscope_demo`:

- `created_at` range:
  - 2026-04-02 10:14:51
  - 2026-04-02 10:16:05
- event timestamps cover a narrower recent batch period

`chainscope`:

- `created_at` range:
  - 2026-03-25 03:16:54
  - 2026-04-05 06:50:07
- event timestamps cover a broader continuous period

### Impact

- `yuchao_chainscope_demo` looks like a compact batch-generated event load.
- `chainscope` looks more like a continuously updated operational feed.
- Event recency and trend analysis should not be compared directly without acknowledging the ingestion model difference.

### `performance_metrics`

`yuchao_chainscope_demo`:

- 6 total rows
- one row each for:
  - `avg_liquidity_usd`
  - `dex_count`
  - `pool_count`
  - `price_history_count`
  - `swap_count`
  - `token_count`
- all recorded at `2026-04-02 09:52:59`

`chainscope`:

- 104,924 total rows
- 4 high-frequency time-series metrics:
  - `qps`
  - `write_throughput`
  - `query_latency`
  - `active_connections`
- time range:
  - 2026-03-17 15:04:27
  - 2026-04-05 06:50:07

### Impact

- These are not interchangeable metric tables.
- `yuchao_chainscope_demo` stores snapshot-style summary metrics.
- `chainscope` stores operational time-series telemetry.
- Any metrics dashboard or monitoring logic must branch by database or align the schema and ingestion contract first.

## Interpretation

The evidence supports the following interpretation:

- `yuchao_chainscope_demo` is a more complete demo or benchmark-ready analytical dataset.
- `chainscope` is closer to a live or continuously ingested environment, but it is missing several downstream tables that would be needed for a full analytical or demo experience.

This means the two databases are comparable at the table-name level, but not at the semantic dataset level.

## Recommended Usage Guidance

Use `yuchao_chainscope_demo` when:

- you need a complete demo dataset
- you need downstream derived tables populated
- you need stable embedding coverage
- you need richer wallet profile behavior fields

Use `chainscope` when:

- you want to inspect a more live-looking operational feed
- you want broader recent pool coverage
- you want high-frequency performance telemetry

Do not assume cross-database interchangeability for:

- `wallet_profiles`
- `swap_transactions.timestamp`
- `performance_metrics`
- any feature depending on `price_history`, `pool_snapshots`, or `wallet_profiles`

## Final Conclusion

The databases share the same top-level model, but they differ in both schema detail and data meaning.

The single major DDL difference is `wallet_profiles`, but the larger operational risk comes from data completeness and semantic drift:

- empty downstream tables in `chainscope`
- different time-unit semantics in `swap_transactions.timestamp`
- different operational meaning in `performance_metrics`
- different coverage and source composition in embedding and event tables

For validation, analytics, and product behavior checks, they should be treated as related but non-equivalent environments.
