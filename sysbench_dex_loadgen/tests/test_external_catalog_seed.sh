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

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cp "$FIXTURE_DIR"/manifest.json "$tmpdir/manifest.json"
cp "$FIXTURE_DIR"/catalog_tokens.json "$tmpdir/catalog_tokens.json"
cp "$FIXTURE_DIR"/catalog_pools.json "$tmpdir/catalog_pools.json"

python3 - "$tmpdir/catalog_pools.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
payload = json.loads(path.read_text())
payload[0]["dex_id"] = "raydium"
payload[0]["price_usd"] = 0
payload[0]["liquidity_usd"] = 0
payload[0]["volume_24h"] = 0
path.write_text(json.dumps(payload, indent=2) + "\n")
PY

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=tiny \
  --catalog-path="$tmpdir" \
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
SELECT COUNT(*) = 0 FROM tokens WHERE logo_url IS NULL OR logo_url = '';
SELECT COUNT(*) > 0 FROM pools WHERE dex IS NOT NULL;
SELECT COUNT(*) > 0 FROM token_safety WHERE is_verified = 1;
SELECT COUNT(*) = 0
FROM pools p
LEFT JOIN tokens t1 ON p.token_base_address = t1.address
LEFT JOIN tokens t2 ON p.token_quote_address = t2.address
WHERE t1.address IS NULL OR t2.address IS NULL;
SELECT COUNT(*) = 0
FROM (
  SELECT LOWER(dex) AS dex_key
  FROM pools
  GROUP BY LOWER(dex)
  HAVING COUNT(DISTINCT dex) > 1
) dupes;
SELECT COUNT(*) = 0 FROM pools WHERE price_usd <= 0 OR price_usd > 500;
SELECT COUNT(*) = 0 FROM pools WHERE liquidity_usd <= 0;
SELECT COUNT(*) = 0 FROM pools WHERE volume_24h <= 0;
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
test "${results[8]}" = "1"
test "${results[9]}" = "1"
test "${results[10]}" = "1"
