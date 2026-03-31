#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_snapshot_to_seed_workflow}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

seed_config="$tmpdir/seeds.json"
printf '%s\n' \
  '{' \
  '  "chain_id": "solana",' \
  '  "seeds": [' \
  '    {' \
  '      "symbol": "SOL",' \
  '      "address": "So11111111111111111111111111111111111111112",' \
  '      "role": "quote",' \
  '      "required": true' \
  '    }' \
  '  ]' \
  '}' >"$seed_config"

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output" \
  --seed-config "$seed_config" \
  --max-depth 0 \
  --min-liquidity-usd 0 \
  --min-volume-24h-usd 0 \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_seed_pairs.json \
  >/dev/null

test -f "$tmpdir/output/distilled/manifest.json"

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"

"${MYSQL[@]}" "$DB" <<'SQL'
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
  --catalog-path="$tmpdir/output/distilled" \
  --token-count=2 \
  --pool-count=1 \
  --swap-count=0 \
  --history-hours=1 \
  run

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) >= 3 FROM tokens;
SELECT COUNT(*) >= 2 FROM pools;
SELECT COUNT(*) = 2
FROM pools
WHERE address IN ('pool-bonk-sol', 'pool-sol-usdc');
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
