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
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
