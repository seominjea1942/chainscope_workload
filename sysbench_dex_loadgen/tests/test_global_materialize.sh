#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_global_materialize}"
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
  --token-count=128
  --pool-count=256
  --hot-pool-count=24
  --warm-pool-count=72
  --swap-count=1200
  --event-count=256
  --history-hours=24
  --candle-interval-min=60
)

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=bootstrap \
  run >/dev/null

for shard_id in 0 1; do
  sysbench sysbench_dex_loadgen/prepare_full.lua \
    "${common_args[@]}" \
    --phase=shard-prepare \
    --run-id=materialize-run \
    --shard-count=2 \
    --shard-id="$shard_id" \
    run >/dev/null
done

before=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history;
SELECT COUNT(*) FROM swap_transactions;
SQL
))

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=materialize \
  --run-id=materialize-run \
  run >/dev/null

after=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history;
SELECT COUNT(*) FROM swap_transactions;
SELECT COUNT(*) FROM wallet_profiles;
SELECT COUNT(*) FROM pool_stats_live;
SELECT COUNT(*) FROM pattern_shape_embeddings;
SELECT COUNT(*) FROM pool_snapshots;
SELECT COUNT(*) FROM performance_metrics;
SELECT COUNT(*) FROM event_templates;
SELECT COUNT(*) FROM api_cache;
SELECT phase FROM prepare_runs WHERE run_id = 'materialize-run';
SELECT shard_count FROM prepare_runs WHERE run_id = 'materialize-run';
SQL
))

test "${before[0]}" -gt 0
test "${before[1]}" -gt 0
test "${before[0]}" = "${after[0]}"
test "${before[1]}" = "${after[1]}"
test "${after[2]}" -gt 0
test "${after[3]}" -gt 0
test "${after[4]}" -gt 0
test "${after[5]}" -gt 0
test "${after[6]}" -gt 0
test "${after[7]}" -gt 0
test "${after[8]}" -gt 0
test "${after[9]}" = "materialize"
test "${after[10]}" = "2"
