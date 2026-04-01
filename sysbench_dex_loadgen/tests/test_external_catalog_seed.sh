#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_external_catalog_seed}"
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
  --token-count=6 \
  --pool-count=5 \
  --swap-count=50 \
  --history-hours=2 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) >= 6 FROM tokens;
SELECT COUNT(*) >= 5 FROM pools;
SELECT COUNT(*) = 3
FROM pools
WHERE address IN ('pool-alpha-aaa', 'pool-alpha-bbb', 'pool-beta-ccc');
SELECT COUNT(*) > 0 FROM tokens WHERE logo_url IS NOT NULL;
SELECT COUNT(*) > 0 FROM pools WHERE dex IS NOT NULL;
SELECT COUNT(*) > 0 FROM token_safety WHERE is_verified = 1;
SELECT COUNT(*) = 0
FROM pools p
LEFT JOIN tokens t1 ON p.token_base_address = t1.address
LEFT JOIN tokens t2 ON p.token_quote_address = t2.address
WHERE t1.address IS NULL OR t2.address IS NULL;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
test "${results[4]}" = "1"
test "${results[5]}" = "1"
test "${results[6]}" = "1"
