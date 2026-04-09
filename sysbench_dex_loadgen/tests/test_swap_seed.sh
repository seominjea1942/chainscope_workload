#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_swap_seed}"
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
  --swap-count=20000 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) >= 20000 FROM swap_transactions;
SELECT COUNT(*) = 0
FROM swap_transactions st
LEFT JOIN pools p ON st.pool_address = p.address
WHERE p.address IS NULL;
SELECT COUNT(*) > 0
FROM swap_transactions
WHERE signature IS NOT NULL AND dex IS NOT NULL AND base_amount IS NOT NULL AND quote_amount IS NOT NULL;
SELECT COUNT(*) > 0
FROM swap_transactions
WHERE timestamp >= 1000000000000;
SELECT COUNT(*) > 0
FROM swap_transactions
WHERE trader_wallet REGEXP '^[1-9A-HJ-NP-Za-km-z]{32,44}$';
SELECT COUNT(*) = 0
FROM swap_transactions
WHERE base_amount <= 0 OR quote_amount <= 0;
SELECT COUNT(*) = 0
FROM pools
WHERE price_usd <= 0 OR price_usd > 500;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
test "${results[5]}" = "1"
test "${results[6]}" = "1"
