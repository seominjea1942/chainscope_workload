# yuchao_chainscope_demo Live Load Validation

Date: 2026-04-09

This record captures a short live workload exercise against the rebuilt
`yuchao_chainscope_demo` TiDB Cloud database after the dataset guardrail fixes.

## Goal

Run a live append workload against the verified `2000 tokens / 3000 pools`
dataset with an event-level read:write ratio of `7:3`, then confirm that:

- swaps continue to append successfully
- price history continues to refresh without duplicate current-interval candles
- the DEX casing, pool metric, and swap amount regressions remain resolved

## Target

- Database: `yuchao_chainscope_demo`
- Dataset shape before live run:
  - `tokens = 2000`
  - `pools = 3000`
  - `swap_transactions = 60715`
  - `price_history = 432000` from the just-finished seed/materialize run

## Notes

`run_live.lua` uses `cfg.write_ratio` as the write-event percentage.

- `--write-ratio=30` means:
  - about `30%` write events
  - about `70%` read events
  - event-level read:write ratio `7:3`

This does **not** mean the final SQL statement counters will show the same
`7:3` ratio, because one write event can emit multiple SQL statements:

- swap append
- current-interval candle refresh
- periodic derived-table refresh
- final coordinator refresh in `thread_done()`

## Command

Environment variables were exported in-shell and are omitted here for safety.

```bash
env -u http_proxy -u https_proxy -u all_proxy \
  ./sysbench_dex_loadgen/run.sh live \
  --mysql-host="$TIDB_HOST" \
  --mysql-port="$TIDB_PORT" \
  --mysql-user="$TIDB_USER" \
  --mysql-password="$TIDB_PASS" \
  --mysql-db="$TIDB_DB" \
  --mysql-ssl=on \
  --profile=validation \
  --token-count=2000 \
  --pool-count=3000 \
  --swap-count=60000 \
  --wallet-count=10000 \
  --event-count=1500 \
  --history-hours=72 \
  --threads=4 \
  --time=60 \
  --write-ratio=30
```

## Sysbench Result

Observed output:

```text
SQL statistics:
    queries performed:
        read:                            722
        write:                           1781
        other:                           2073
        total:                           4576
    transactions:                        2214   (9.36 per sec.)
    queries:                             4576   (19.34 per sec.)
    ignored errors:                      0      (0.00 per sec.)
    reconnects:                          0      (0.00 per sec.)

General statistics:
    total time:                          236.5889s
    total number of events:              2214

Latency (ms):
         min:                                   69.72
         avg:                                  108.43
         max:                                 5497.00
         95th percentile:                        0.00
         sum:                               240064.92

Threads fairness:
    events (avg/stddev):           553.5000/239.76
    execution time (avg/stddev):   60.0162/0.02
```

Interpretation:

- The `60s` event window completed as configured.
- End-to-end command time was longer because the coordinator still had to refresh
  materialized tables after the timed event loop finished.
- There were no ignored errors and no reconnects.

## Before / After

Measured results:

- `swap_transactions` before live: `60715`
- `swap_transactions` after live: `68475`
- swap row delta: `+7760`
- swaps with `created_at >= NOW() - INTERVAL 10 MINUTE`: `7765`
- `price_history` after live: `432369`
- `price_history` delta vs. seed baseline `432000`: `+369`
- duplicate `(pool_address, timestamp)` candles after live: `0`
- `pool_stats_live` rows after live: `3000`
- `SUM(pool_stats_live.txn_count_24h)` after live: `8475`

Latest swap write timestamp observed from `swap_transactions.created_at`:

- `2026-04-09 06:05:09.567000`

## Quality Checks After Load

The same regression checks remained clean after the live workload:

- pools with `price_usd > 500`: `0`
- pools with non-positive or null `price_usd`: `0`
- pools with non-positive or null `liquidity_usd`: `0`
- pools with non-positive or null `volume_24h`: `0`
- swaps with non-positive or null `base_amount` or `quote_amount`: `0`
- case-split DEX keys after lowercasing: `0`

Representative verification SQL:

```sql
SELECT COUNT(*) FROM pools WHERE price_usd > 500;
SELECT COUNT(*) FROM pools
WHERE price_usd IS NULL OR price_usd <= 0
   OR liquidity_usd IS NULL OR liquidity_usd <= 0
   OR volume_24h IS NULL OR volume_24h <= 0;
SELECT COUNT(*) FROM swap_transactions
WHERE base_amount IS NULL OR base_amount <= 0
   OR quote_amount IS NULL OR quote_amount <= 0;
SELECT COUNT(*)
FROM (
  SELECT LOWER(dex) AS dex_key
  FROM pools
  WHERE dex IS NOT NULL AND dex <> ''
  GROUP BY LOWER(dex)
  HAVING COUNT(DISTINCT dex) > 1
) q;
SELECT COUNT(*)
FROM (
  SELECT pool_address, timestamp
  FROM price_history
  GROUP BY pool_address, timestamp
  HAVING COUNT(*) > 1
) q;
```

## Conclusion

The `yuchao_chainscope_demo` database accepted a short live workload under the
requested event-level read:write ratio `7:3` (`--write-ratio=30`), appended new
swaps, refreshed recent candles, and preserved the previously fixed dataset
guardrails.
