#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_schema_smoke}"
MYSQL=(mysql -h "$HOST" -P "$PORT" -u "$USER")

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
  --history-hours=6 \
  --schema-mode=auto \
  --schema-only=true \
  --dry-run=false \
  run

"${MYSQL[@]}" "$DB" -e "SHOW TABLES LIKE 'price_history';" | grep -q "price_history"
