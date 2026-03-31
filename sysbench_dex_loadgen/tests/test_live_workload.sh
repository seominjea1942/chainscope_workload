#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_live_workload}"

MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")
if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"

"${MYSQL[@]}" "$DB" <<'SQL'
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
  run >/dev/null

before="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM swap_transactions')"
before_history="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM price_history')"
before_stats="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM pool_stats_live')"

sysbench sysbench_dex_loadgen/run_live.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --threads=2 \
  --events=12 \
  --time=10 \
  run >/dev/null

after="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM swap_transactions')"
after_history="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM price_history')"
after_stats="$("${MYSQL[@]}" "$DB" -e 'SELECT COUNT(*) FROM pool_stats_live')"

test "$after" -gt "$before"
test "$after_history" -gt "$before_history"
test "$after_stats" -gt "0"
