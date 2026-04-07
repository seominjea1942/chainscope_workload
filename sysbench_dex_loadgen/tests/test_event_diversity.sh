#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_event_diversity}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

"${MYSQL[@]}" -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --pool-count=160 \
  --swap-count=50000 \
  --event-count=5000 \
  --history-hours=96 \
  --seed=1 \
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(DISTINCT event_type) >= 5 FROM defi_events;
SELECT COUNT(*) = 0 FROM defi_events WHERE event_type IS NULL OR event_type = '';
SELECT COUNT(DISTINCT pool_address) >= 100 FROM defi_events;
SELECT COUNT(DISTINCT description) >= 250 FROM defi_events;
SELECT COUNT(*) = 0
FROM (
  SELECT pool_address, trader_wallet, description, COUNT(*) AS cnt
  FROM (
    SELECT pool_address, trader_wallet, description
    FROM defi_events
    ORDER BY timestamp DESC
    LIMIT 200
  ) recent
  GROUP BY pool_address, trader_wallet, description
  HAVING cnt > 3
) dupes;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
