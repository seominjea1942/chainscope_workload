#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_external_catalog_minimum_targets}"
FIXTURE_DIR="sysbench_dex_loadgen/tests/fixtures/external_catalog"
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
  --profile=tiny \
  --catalog-path="$FIXTURE_DIR" \
  --token-count=2 \
  --pool-count=2 \
  --swap-count=0 \
  --history-hours=2 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) >= 4 FROM tokens;
SELECT COUNT(*) >= 3 FROM pools;
SELECT COUNT(*) = 4
FROM tokens
WHERE address IN ('quote-usdc', 'quote-sol', 'token-alpha', 'token-beta');
SELECT COUNT(*) = 3
FROM pools
WHERE address IN ('pool-alpha-aaa', 'pool-alpha-bbb', 'pool-beta-ccc');
SELECT COUNT(*) > 0 FROM tokens WHERE logo_url IS NOT NULL;
SELECT COUNT(*) > 0 FROM pools WHERE dex IS NOT NULL;
SELECT ROUND(MAX(CASE WHEN pool_address = 'pool-alpha-aaa' THEN close END), 8) <>
       ROUND(MAX(CASE WHEN pool_address = 'pool-alpha-bbb' THEN close END), 8)
FROM price_history
WHERE pool_address IN ('pool-alpha-aaa', 'pool-alpha-bbb');
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
test "${results[5]}" = "1"
test "${results[6]}" = "1"
