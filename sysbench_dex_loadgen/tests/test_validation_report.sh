#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_validation_report}"

MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")
if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "DROP DATABASE IF EXISTS \`$DB\`; CREATE DATABASE \`$DB\`;"

output="$(sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --history-hours=6 \
  run)"

grep -q "Validation Summary" <<<"$output"
grep -q "swap_transactions" <<<"$output"
grep -q "price_history" <<<"$output"
grep -q "pool_stats_live" <<<"$output"
grep -q "pattern_embeddings" <<<"$output"
grep -q "pattern_shape_embeddings" <<<"$output"
grep -q "pool_snapshots" <<<"$output"
