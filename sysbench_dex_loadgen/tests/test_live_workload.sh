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
read -r before_events_count before_wallet_profiles_count <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  (SELECT COUNT(*) FROM defi_events),
  (SELECT COUNT(*) FROM wallet_profiles);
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
read -r after_events_count after_wallet_profiles_count <<<"$("${MYSQL[@]}" "$DB" <<'SQL'
SELECT
  (SELECT COUNT(*) FROM defi_events),
  (SELECT COUNT(*) FROM wallet_profiles);
SQL
)"

test "$after" -gt "$before"
test "$after_history_max" -gt "$before_history_max"
test "$after_stats_count" -gt "0"
test "$after_stats_txns" -gt "$before_stats_txns"
test "$after_stats_updated" -ge "$before_stats_updated"
test "$after_stats" != "$before_stats"
test "$after_events_count" -gt "$before_events_count"
test "$after_wallet_profiles_count" -eq "$before_wallet_profiles_count"
test "$duplicate_candles" -eq "0"
