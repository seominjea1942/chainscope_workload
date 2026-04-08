#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_derived_tables}"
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
  --swap-count=50000 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) > 0 FROM wallet_profiles;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE first_seen IS NOT NULL AND last_seen IS NOT NULL;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE first_seen <= last_seen;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE buy_count IS NOT NULL;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE sell_count IS NOT NULL;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE pools_traded IS NOT NULL;
SELECT COUNT(*) > 0 FROM wallet_profiles WHERE avg_trade_size IS NOT NULL;
SELECT COUNT(*) > 0
FROM wallet_profiles
WHERE address REGEXP '^[1-9A-HJ-NP-Za-km-z]{32,44}$';
SELECT COUNT(*) > 0 FROM pool_stats_live;
SELECT COUNT(*) > 0 FROM defi_events;
SELECT COUNT(*) > 0
FROM defi_events
WHERE description IS NOT NULL AND description <> '' AND timestamp IS NOT NULL;
SELECT COUNT(*) > 0
FROM defi_events
WHERE timestamp >= 1000000000000;
SELECT COUNT(*) = 0
FROM defi_events
WHERE pool_address IS NOT NULL AND (dex IS NULL OR dex = '');
SELECT COUNT(*) = 0
FROM defi_events
WHERE event_type IN ('whale', 'large_trade', 'smart_money')
  AND (trader_wallet IS NULL OR trader_wallet = '');
SELECT COUNT(*) = 0
FROM defi_events e
LEFT JOIN pools p ON e.pool_address = p.address
WHERE e.pool_address IS NOT NULL AND p.address IS NULL;
SELECT COUNT(*) = 0
FROM defi_events
WHERE event_type IS NULL
   OR event_type = ''
   OR event_type NOT IN ('swap','whale','large_trade','smart_money','liquidity_add','liquidity_remove','new_pool');
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
test "${results[5]}" = "1"
test "${results[6]}" = "1"
test "${results[7]}" = "1"
test "${results[8]}" = "1"
test "${results[9]}" = "1"
test "${results[10]}" = "1"
test "${results[11]}" = "1"
test "${results[12]}" = "1"
test "${results[13]}" = "1"
test "${results[14]}" = "1"
