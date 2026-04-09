#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_bootstrap_phase}"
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
  --phase=bootstrap \
  --schema-mode=portable \
  --token-count=5000 \
  --pool-count=8000 run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM tokens;
SELECT COUNT(*) FROM pools;
SELECT COUNT(*) FROM token_safety;
SELECT COUNT(*) FROM pattern_embeddings;
SELECT COUNT(*) FROM pattern_shape_embeddings;
SELECT COUNT(*) FROM swap_transactions;
SQL
))

test "${results[0]}" = "5000"
test "${results[1]}" = "8000"
test "${results[2]}" = "5000"
test "${results[3]}" = "8000"
test "${results[4]}" = "0"
test "${results[5]}" = "0"
