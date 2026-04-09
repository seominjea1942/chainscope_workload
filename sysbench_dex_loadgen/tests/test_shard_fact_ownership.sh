#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_shard_fact_ownership}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

COMMON_ARGS=(
  --mysql-host="$HOST"
  --mysql-port="$PORT"
  --mysql-user="$USER"
  --mysql-password="$PASS"
  --mysql-db="$DB"
  --profile=validation
  --token-count=64
  --pool-count=96
  --swap-count=2000
  --history-hours=6
  --candle-interval-min=30
  --hot-pool-count=12
  --warm-pool-count=24
  --schema-mode=portable
)

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${COMMON_ARGS[@]}" \
  --phase=bootstrap \
  run >/dev/null

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${COMMON_ARGS[@]}" \
  --phase=shard-prepare \
  --run-id=ownership-run \
  --shard-count=2 \
  --shard-id=0 \
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history WHERE MOD(CRC32(pool_address), 2) <> 0;
SELECT COUNT(*) FROM swap_transactions WHERE MOD(CRC32(pool_address), 2) <> 0;
SELECT COUNT(*) > 0 FROM price_history;
SELECT COUNT(*) > 0 FROM swap_transactions;
SQL
))

test "${results[0]}" = "0"
test "${results[1]}" = "0"
test "${results[2]}" = "1"
test "${results[3]}" = "1"

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${COMMON_ARGS[@]}" \
  --phase=shard-prepare \
  --run-id=ownership-run \
  --shard-count=2 \
  --shard-id=1 \
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history WHERE MOD(CRC32(pool_address), 2) = 1;
SELECT COUNT(*) FROM swap_transactions WHERE MOD(CRC32(pool_address), 2) = 1;
SELECT COUNT(*) FROM swap_transactions;
SELECT COUNT(*) FROM prepare_shard_progress WHERE status = 'completed';
SQL
))

test "${results[0]}" -gt 0
test "${results[1]}" -gt 0
test "${results[2]}" = "2000"
test "${results[3]}" = "2"
