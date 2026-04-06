#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_live_workload}"

MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")
if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"

"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --history-hours=6 \
  run >/dev/null

before="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM swap_transactions')"
read -r before_history_count before_history_max <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*), COALESCE(MAX(timestamp), 0) FROM price_history;
SQL
)"
read -r before_stats_count before_stats_txns before_stats_updated <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  COUNT(*),
  COALESCE(SUM(txn_count_24h), 0),
  COALESCE(MAX(UNIX_TIMESTAMP(updated_at)), 0)
FROM pool_stats_live;
SQL
)"
before_stats="${before_stats_count}:${before_stats_txns}:${before_stats_updated}"
read -r before_snapshot_count before_snapshot_max before_shape_updated before_api_swaps <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  (SELECT COUNT(*) FROM pool_snapshots),
  (SELECT COALESCE(MAX(UNIX_TIMESTAMP(snapshot_time)), 0) FROM pool_snapshots),
  (SELECT COALESCE(MAX(UNIX_TIMESTAMP(updated_at)), 0) FROM pattern_shape_embeddings),
  (SELECT COALESCE(JSON_UNQUOTE(JSON_EXTRACT(value, '$.swaps')), 0) FROM api_cache WHERE cache_key = 'seed:history');
SQL
)"

sysbench sysbench_dex_loadgen/run_live.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --history-hours=6 \
  --threads=2 \
  --events=32 \
  --time=10 \
  run >/dev/null

after="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM swap_transactions')"
read -r after_history_count after_history_max <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*), COALESCE(MAX(timestamp), 0) FROM price_history;
SQL
)"
read -r after_stats_count after_stats_txns after_stats_updated <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  COUNT(*),
  COALESCE(SUM(txn_count_24h), 0),
  COALESCE(MAX(UNIX_TIMESTAMP(updated_at)), 0)
FROM pool_stats_live;
SQL
)"
duplicate_candles="$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*)
FROM (
  SELECT pool_address, timestamp
  FROM price_history
  GROUP BY pool_address, timestamp
  HAVING COUNT(*) > 1
) dupes;
SQL
)"
after_stats="${after_stats_count}:${after_stats_txns}:${after_stats_updated}"
read -r after_snapshot_count after_snapshot_max after_shape_updated after_api_swaps after_pattern_count after_metric_count after_template_count after_cache_count <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  (SELECT COUNT(*) FROM pool_snapshots),
  (SELECT COALESCE(MAX(UNIX_TIMESTAMP(snapshot_time)), 0) FROM pool_snapshots),
  (SELECT COALESCE(MAX(UNIX_TIMESTAMP(updated_at)), 0) FROM pattern_shape_embeddings),
  (SELECT COALESCE(JSON_UNQUOTE(JSON_EXTRACT(value, '$.swaps')), 0) FROM api_cache WHERE cache_key = 'seed:history'),
  (SELECT COUNT(*) FROM pattern_embeddings),
  (SELECT COUNT(*) FROM performance_metrics),
  (SELECT COUNT(*) FROM event_templates),
  (SELECT COUNT(*) FROM api_cache);
SQL
)"

test "$after" -gt "$before"
test "$after_history_count" -gt "$before_history_count"
test "$after_history_max" -gt "$before_history_max"
test "$after_stats_count" -gt "0"
test "$after_stats_txns" -gt "$before_stats_txns"
test "$after_stats_updated" -ge "$before_stats_updated"
test "$after_stats" != "$before_stats"
test "$after_snapshot_count" -gt "0"
test "$after_snapshot_max" -gt "$before_snapshot_max"
test "$after_shape_updated" -gt "$before_shape_updated"
test "$after_api_swaps" -gt "$before_api_swaps"
test "$after_pattern_count" -gt "0"
test "$after_metric_count" -gt "0"
test "$after_template_count" -gt "0"
test "$after_cache_count" -gt "0"
test "$duplicate_candles" -eq "0"
