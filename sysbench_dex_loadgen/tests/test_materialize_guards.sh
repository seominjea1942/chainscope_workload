#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_materialize_guards}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

common_args=(
  --mysql-host="$HOST"
  --mysql-port="$PORT"
  --mysql-user="$USER"
  --mysql-password="$PASS"
  --mysql-db="$DB"
  --profile=validation
  --schema-mode=portable
  --token-count=64
  --pool-count=96
  --hot-pool-count=12
  --warm-pool-count=24
  --swap-count=400
  --event-count=64
  --history-hours=6
  --candle-interval-min=30
)

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=bootstrap \
  run >/dev/null

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=shard-prepare \
  --run-id=guard-run \
  --shard-count=2 \
  --shard-id=0 \
  run >/dev/null

set +e
missing_run_output="$(
  sysbench sysbench_dex_loadgen/prepare_full.lua \
    "${common_args[@]}" \
    --phase=materialize \
    run 2>&1
)"
missing_run_status=$?
set -e

test "$missing_run_status" -ne 0
grep -q "run-id is required for phase=materialize" <<<"$missing_run_output"

set +e
incomplete_output="$(
  sysbench sysbench_dex_loadgen/prepare_full.lua \
    "${common_args[@]}" \
    --phase=materialize \
    --run-id=guard-run \
    run 2>&1
)"
incomplete_status=$?
set -e

test "$incomplete_status" -ne 0
grep -q "materialize requires all shard-prepare shards to complete" <<<"$incomplete_output"

run_state=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT phase FROM prepare_runs WHERE run_id = 'guard-run';
SELECT shard_count FROM prepare_runs WHERE run_id = 'guard-run';
SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = 'guard-run' AND status = 'completed';
SQL
))

test "${run_state[0]}" = "shard-prepare"
test "${run_state[1]}" = "2"
test "${run_state[2]}" = "1"
