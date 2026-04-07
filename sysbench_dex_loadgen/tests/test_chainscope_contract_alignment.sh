#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_contract_alignment}"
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
  --token-count=8 \
  --pool-count=8 \
  --wallet-count=64 \
  --swap-count=2000 \
  --event-count=100 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) = 1
FROM information_schema.columns
WHERE table_schema = DATABASE()
  AND table_name = 'wallet_profiles'
  AND column_name = 'label'
  AND data_type = 'varchar';
SELECT COUNT(*) = 1
FROM information_schema.columns
WHERE table_schema = DATABASE()
  AND table_name = 'wallet_profiles'
  AND column_name = 'total_volume_usd'
  AND data_type = 'double';
SELECT COUNT(*) = 0
FROM information_schema.columns
WHERE table_schema = DATABASE()
  AND table_name = 'wallet_profiles'
  AND column_name IN ('buy_count', 'sell_count', 'pools_traded', 'avg_trade_size');
SELECT COUNT(*) = 1
FROM information_schema.statistics
WHERE table_schema = DATABASE()
  AND table_name = 'wallet_profiles'
  AND index_name = 'idx_volume'
  AND column_name = 'total_volume_usd';
SELECT COUNT(*) > 0
FROM swap_transactions
WHERE timestamp >= 1000000000000;
SELECT (MAX(timestamp) - MIN(timestamp)) >= (27 * 24 * 60 * 60 * 1000)
FROM swap_transactions;
SELECT COUNT(*) > 0
FROM wallet_profiles
WHERE first_seen IS NOT NULL AND last_seen IS NOT NULL AND first_seen <= last_seen;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
test "${results[5]}" = "1"
test "${results[6]}" = "1"
