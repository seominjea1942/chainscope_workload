#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_shard_prepare_replay}"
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
  --profile=validation \
  --schema-mode=portable \
  --phase=bootstrap \
  --token-count=128 \
  --pool-count=256 \
  --hot-pool-count=32 \
  --warm-pool-count=96 \
  --swap-count=1000 \
  --history-hours=24 \
  --candle-interval-min=60 \
  run >/dev/null

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=validation \
  --schema-mode=portable \
  --phase=shard-prepare \
  --run-id=replay-run \
  --shard-count=2 \
  --shard-id=0 \
  --token-count=128 \
  --pool-count=256 \
  --hot-pool-count=32 \
  --warm-pool-count=96 \
  --swap-count=1000 \
  --history-hours=24 \
  --candle-interval-min=60 \
  run >/dev/null

before=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history WHERE generation_key LIKE 'ph:replay-run:0:%';
SELECT COUNT(*) FROM swap_transactions WHERE generation_key LIKE 'sw:replay-run:0:%';
SELECT COUNT(DISTINCT generation_key) FROM price_history WHERE generation_key LIKE 'ph:replay-run:0:%';
SELECT COUNT(DISTINCT generation_key) FROM swap_transactions WHERE generation_key LIKE 'sw:replay-run:0:%';
SQL
))

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=validation \
  --schema-mode=portable \
  --phase=shard-prepare \
  --run-id=replay-run \
  --shard-count=2 \
  --shard-id=0 \
  --token-count=128 \
  --pool-count=256 \
  --hot-pool-count=32 \
  --warm-pool-count=96 \
  --swap-count=1000 \
  --history-hours=24 \
  --candle-interval-min=60 \
  run >/dev/null

after=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history WHERE generation_key LIKE 'ph:replay-run:0:%';
SELECT COUNT(*) FROM swap_transactions WHERE generation_key LIKE 'sw:replay-run:0:%';
SELECT COUNT(DISTINCT generation_key) FROM price_history WHERE generation_key LIKE 'ph:replay-run:0:%';
SELECT COUNT(DISTINCT generation_key) FROM swap_transactions WHERE generation_key LIKE 'sw:replay-run:0:%';
SQL
))

test "${before[0]}" -gt 0
test "${before[1]}" -gt 0
test "${before[0]}" = "${before[2]}"
test "${before[1]}" = "${before[3]}"
test "${before[0]}" = "${after[0]}"
test "${before[1]}" = "${after[1]}"
test "${after[0]}" = "${after[2]}"
test "${after[1]}" = "${after[3]}"
