# TiDB Cloud Prepare Run Report

Date: 2026-03-26

Target:
- Host: `<tidb-cloud-host>:4000`
- Database: `chainscope_demo`
- TLS mode: `VERIFY_IDENTITY`

## 1. Operations Log

1. Validated direct connectivity to the TiDB Cloud endpoint with the `mysql` CLI using TLS verification and the system CA bundle at `/etc/ssl/cert.pem`.
2. Attempted to run the existing `sysbench_dex_loadgen/prepare_full.lua` directly against TiDB Cloud.
3. Hit a client-side TLS blocker in `sysbench` / `libmariadb`:
   - Error: `TLS/SSL error: No such file or directory (2)`
   - Practical impact: the current `sysbench` binary could enable SSL, but it did not expose the CA-path handling needed to match the working `mysql` CLI configuration.
4. Switched to a streaming prepare path that still reused the current generator logic:
   - `schema.lua`
   - `catalog.lua`
   - `history.lua`
   - `derive.lua`
   - `config.lua`
5. Verified the streaming path with a small smoke load first.
6. Re-ran the final bulk prepare with batching optimizations:
   - merged row-by-row `tokens`, `pools`, and `token_safety` inserts into multi-value statements
   - used `insert_batch_size=50000` for `price_history` and `swap_transactions`
7. Final bulk run window:
   - Start: `2026-03-26T07:46:35Z`
   - Completed by: `2026-03-26T08:05:51Z`
8. Final generator parameters:
   - `profile=large`
   - `token_count=3000`
   - `pool_count=3000`
   - `swap_count=10000000`
   - `wallet_count=30000`
   - `event_count=500000`
   - `history_hours=17.7834`
   - `candle_interval_min=1`
   - `insert_batch_size=50000`
   - `seed=20260326`
   - `whale_wallet_ratio=0.03`

## 2. Final Output Data Results

Exact row counts were collected with `COUNT(*)`.

Estimated table sizes were collected from `information_schema.tables` as `DATA_LENGTH + INDEX_LENGTH`.

| Table | Exact Rows | Estimated Size | Notes |
|---|---:|---:|---|
| `tokens` | 3,000 | 216.61 KB | matched target count |
| `pools` | 3,000 | 380.86 KB | matched target count |
| `swap_transactions` | 10,000,000 | 1323.10 MB | matched target count |
| `wallet_profiles` | 2,258 | 1.71 KB | lower than the reference target because profiles are derived only from wallets that became active under the weighted swap distribution |
| `token_safety` | 3,000 | 270.13 KB | matched target count |
| `defi_events` | 500,000 | 0.17 KB | matched target count; small-table size estimate is clearly under-reported by TiDB stats |
| `price_history` | 3,201,000 | 486.33 MB | effectively matched the `~3.2M` target |

Totals:
- Exact rows: `13,712,258`
- Estimated size: `1810.28 MB` (`~1.77 GiB`)

Notes:
- The row targets were largely met. The main exception was `wallet_profiles`, which is derived from actual active wallets rather than forced to the configured ceiling.
- TiDB Serverless size metadata is suitable as an estimate for large tables, but it clearly under-reports some small tables. The exact row counts should be treated as authoritative; sizes should be treated as best-effort estimates.
