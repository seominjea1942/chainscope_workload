#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_pool_stats_live}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"

"${MYSQL[@]}" "$DB" <<'SQL'
DROP TABLE IF EXISTS pool_stats_live;
DROP TABLE IF EXISTS defi_events;
DROP TABLE IF EXISTS wallet_profiles;
DROP TABLE IF EXISTS swap_transactions;
DROP TABLE IF EXISTS price_history;
DROP TABLE IF EXISTS token_safety;
DROP TABLE IF EXISTS pools;
DROP TABLE IF EXISTS tokens;
SQL

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --history-hours=48 \
  --swap-count=5000 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) > 0 FROM pool_stats_live WHERE txn_count_24h > 0;
SELECT COUNT(*) = 0 FROM pool_stats_live WHERE buy_sell_ratio < 0;
SELECT COUNT(*) = 0
FROM pool_stats_live psl
LEFT JOIN pools p ON p.address = psl.pool_address
WHERE p.address IS NULL;
SELECT COALESCE(SUM(txn_count_24h), 0) > 0 FROM pool_stats_live;
SELECT COALESCE(SUM(txn_count_24h), 0) < (SELECT COUNT(*) FROM swap_transactions) FROM pool_stats_live;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
