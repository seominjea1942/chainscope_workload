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

SHARD_ARGS=(
  "${COMMON_ARGS[@]}"
  --phase=shard-prepare
  --run-id=replay-run
  --shard-count=2
  --shard-id=0
)

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${SHARD_ARGS[@]}" \
  run >/dev/null

before=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM swap_transactions;
SELECT COUNT(*) FROM price_history;
SQL
))

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${SHARD_ARGS[@]}" \
  run >/dev/null

after=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM swap_transactions;
SELECT COUNT(*) FROM price_history;
SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = 'replay-run' AND shard_id = 0 AND status = 'completed';
SQL
))

test "${before[0]}" = "${after[0]}"
test "${before[1]}" = "${after[1]}"
test "${after[2]}" = "1"

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${SHARD_ARGS[@]}" \
  --resume-from=swaps \
  run >/dev/null

after_resume=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM swap_transactions;
SELECT COUNT(*) FROM price_history;
SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = 'replay-run' AND shard_id = 0 AND status = 'completed';
SQL
))

test "${before[0]}" = "${after_resume[0]}"
test "${before[1]}" = "${after_resume[1]}"
test "${after_resume[2]}" = "1"
