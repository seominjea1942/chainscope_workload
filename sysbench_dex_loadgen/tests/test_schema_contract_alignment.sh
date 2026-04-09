#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_schema_contract_alignment}"
SCHEMA_MODE="${SCHEMA_MODE:-portable}"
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
  --schema-only=true \
  --schema-mode="$SCHEMA_MODE" \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'wallet_profiles' AND column_name = 'buy_count';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'wallet_profiles' AND column_name = 'sell_count';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'wallet_profiles' AND column_name = 'pools_traded';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'wallet_profiles' AND column_name = 'avg_trade_size';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'pattern_embeddings' AND column_name = 'embedding';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'pattern_shape_embeddings' AND column_name = 'embedding';
SELECT COUNT(*) > 0 FROM information_schema.columns
WHERE table_schema = DATABASE() AND table_name = 'swap_transactions' AND column_name = 'created_at';
SELECT COUNT(*) > 0 FROM information_schema.statistics
WHERE table_schema = DATABASE() AND table_name = 'swap_transactions' AND index_name = 'idx_created_at' AND column_name = 'created_at';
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
