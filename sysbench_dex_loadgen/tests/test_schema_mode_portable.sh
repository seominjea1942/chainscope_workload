#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_schema_mode_portable}"
MYSQL=(mysql -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

"${MYSQL[@]}" -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" <<'SQL'
DROP TABLE IF EXISTS api_cache;
DROP TABLE IF EXISTS event_templates;
DROP TABLE IF EXISTS pool_snapshots;
DROP TABLE IF EXISTS performance_metrics;
DROP TABLE IF EXISTS pattern_shape_embeddings;
DROP TABLE IF EXISTS pattern_embeddings;
DROP TABLE IF EXISTS pool_stats_live;
DROP TABLE IF EXISTS defi_events;
DROP TABLE IF EXISTS wallet_profiles;
DROP TABLE IF EXISTS swap_transactions;
DROP TABLE IF EXISTS price_history;
DROP TABLE IF EXISTS token_safety;
DROP TABLE IF EXISTS pools;
DROP TABLE IF EXISTS tokens;
SQL

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --schema-mode=portable \
  --schema-only=true \
  run

"${MYSQL[@]}" "$DB" -e "SHOW TABLES LIKE 'pattern_embeddings';" | grep -q pattern_embeddings
"${MYSQL[@]}" "$DB" -e "SHOW COLUMNS FROM tokens LIKE 'embedding';" | grep -q embedding
