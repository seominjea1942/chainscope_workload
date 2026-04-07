#!/usr/bin/env bash
set -euo pipefail

: "${TIDB_HOST:?}"
: "${TIDB_PORT:?}"
: "${TIDB_USER:?}"
: "${TIDB_PASS:?}"
: "${TIDB_DB:?}"

TIDB_CA="${TIDB_CA:-}"
MYSQL=(mysql --comments -N -h "$TIDB_HOST" -P "$TIDB_PORT" -u "$TIDB_USER" -p"$TIDB_PASS")
MYSQL_CREATE=(mysql --comments -h "$TIDB_HOST" -P "$TIDB_PORT" -u "$TIDB_USER" -p"$TIDB_PASS")

if [ -n "$TIDB_CA" ]; then
  MYSQL+=(--ssl-mode=VERIFY_CA --ssl-ca="$TIDB_CA")
  MYSQL_CREATE+=(--ssl-mode=VERIFY_CA --ssl-ca="$TIDB_CA")
else
  MYSQL+=(--ssl-mode=REQUIRED)
  MYSQL_CREATE+=(--ssl-mode=REQUIRED)
fi

"${MYSQL_CREATE[@]}" -e "CREATE DATABASE IF NOT EXISTS \`$TIDB_DB\`;"
"${MYSQL[@]}" "$TIDB_DB" < sysbench_dex_loadgen/tests/drop_all.sql
"${MYSQL[@]}" "$TIDB_DB" < sysbench_dex_loadgen/schema.sql

token_input="$(mktemp)"
trap 'rm -f "$token_input"' EXIT
cat >"$token_input" <<'JSON'
[{"address":"token_live","name":"Live Token","symbol":"LIVE"}]
JSON

extract_embedding='import json,sys; print(json.load(sys.stdin)[0]["embedding"])'
token_embedding="$(python3 sysbench_dex_loadgen/tools/generate_token_embeddings.py --mode=synthetic --dim=1536 --input-file="$token_input" | python3 -c "$extract_embedding")"
pattern_embedding="$(python3 sysbench_dex_loadgen/tools/generate_token_embeddings.py --mode=synthetic --dim=32 --input-file="$token_input" | python3 -c "$extract_embedding")"
shape_embedding="$(python3 sysbench_dex_loadgen/tools/generate_token_embeddings.py --mode=synthetic --dim=32 --input-file="$token_input" | python3 -c "$extract_embedding")"

"${MYSQL[@]}" "$TIDB_DB" <<SQL
INSERT INTO tokens (address, name, symbol, decimals, search_popularity)
VALUES ('token_live', 'Live Token', 'LIVE', 9, 42);

INSERT INTO pools (
  address, dex, token_base_symbol, token_base_address, token_quote_symbol, token_quote_address,
  price_usd, price_change_24h, volume_24h, liquidity_usd, market_cap, fdv,
  txns_5m_buys, txns_5m_sells, txns_1h_buys, txns_1h_sells, txns_24h_buys, txns_24h_sells,
  pool_created_at, pool_type
) VALUES (
  'pool_live', 'Orca', 'LIVE', 'token_live', 'USDC', 'quote_usdc',
  1.25, 4.5, 1500, 8000, 250000, 250000,
  4, 3, 22, 18, 120, 90,
  UTC_TIMESTAMP(), 'AMM'
);

INSERT INTO price_history (pool_address, timestamp, open, high, low, close, volume)
VALUES
  ('pool_live', UNIX_TIMESTAMP(UTC_TIMESTAMP()) * 1000, 1.10, 1.26, 1.05, 1.23, 120.50),
  ('pool_live', UNIX_TIMESTAMP(UTC_TIMESTAMP()) * 1000 + 300000, 1.23, 1.28, 1.20, 1.25, 130.25);

UPDATE tokens SET embedding = '${token_embedding}' WHERE address = 'token_live';

INSERT INTO pattern_embeddings (
  pool_address, token_base_address, token_base_symbol, token_quote_symbol, pair_name, dex, chain,
  embedding, volume_24h, liquidity_usd, market_cap, price_usd,
  price_change_5m, price_change_1h, price_change_6h, price_change_24h
) VALUES (
  'pool_live', 'token_live', 'LIVE', 'USDC', 'LIVE/USDC', 'Orca', 'solana',
  '${pattern_embedding}', 1500, 8000, 250000, 1.25,
  0.4, 1.2, 2.8, 4.5
);

INSERT INTO pattern_shape_embeddings (
  pool_address, token_base_symbol, token_quote_symbol, pair_name, dex,
  embedding, volume_24h, liquidity_usd, price_usd, price_change_24h,
  ohlcv_source, candle_count
) VALUES (
  'pool_live', 'LIVE', 'USDC', 'LIVE/USDC', 'Orca',
  '${shape_embedding}', 1500, 8000, 1.25, 4.5,
  'synthetic', 2
);
SQL

token_column="$("${MYSQL[@]}" "$TIDB_DB" -e "SHOW COLUMNS FROM tokens LIKE 'embedding';")"
pattern_column="$("${MYSQL[@]}" "$TIDB_DB" -e "SHOW COLUMNS FROM pattern_embeddings LIKE 'embedding';")"
shape_column="$("${MYSQL[@]}" "$TIDB_DB" -e "SHOW COLUMNS FROM pattern_shape_embeddings LIKE 'embedding';")"

grep -q "vector(1536)" <<<"$token_column"
grep -q "vector(32)" <<<"$pattern_column"
grep -q "vector(32)" <<<"$shape_column"

results=($("${MYSQL[@]}" "$TIDB_DB" <<'SQL'
SELECT COUNT(*) > 0 FROM pattern_embeddings;
SELECT COUNT(*) > 0 FROM pattern_shape_embeddings;
SELECT COUNT(*) > 0 FROM tokens WHERE embedding IS NOT NULL;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
