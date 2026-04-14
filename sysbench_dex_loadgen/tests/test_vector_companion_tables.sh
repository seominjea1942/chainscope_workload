#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

lua - "$ROOT_DIR" <<'LUA'
local root = arg[1]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local vector_tables = require("vector_tables")

local tokens = {
  {address = "token_alpha", symbol = "ALPHA", name = "Alpha Token", search_popularity = 90, category = "token", created_at = "2026-03-31 00:00:00"},
  {address = "token_beta", symbol = "BETA", name = "Beta Token", search_popularity = 70, category = "token", created_at = "2026-03-31 00:00:00"},
}

local pools = {
  {address = "pool_alpha", dex = "Orca", token_base_address = "token_alpha", token_base_symbol = "ALPHA", token_quote_symbol = "USDC", price_usd = 1.25, volume_24h = 1200, liquidity_usd = 5400, market_cap = 22000, price_change_24h = 4.5, price_change_6h = 2.4, price_change_1h = 1.1, price_change_5m = 0.3},
  {address = "pool_beta", dex = "Raydium", token_base_address = "token_beta", token_base_symbol = "BETA", token_quote_symbol = "USDC", price_usd = 0.42, volume_24h = 640, liquidity_usd = 2200, market_cap = 11000, price_change_24h = -3.25, price_change_6h = -1.1, price_change_1h = -0.5, price_change_5m = -0.1},
}

local price_history = {
  {pool_address = "pool_alpha", timestamp = 100, open = 1.10, high = 1.20, low = 1.05, close = 1.15, volume = 12},
  {pool_address = "pool_alpha", timestamp = 200, open = 1.15, high = 1.25, low = 1.10, close = 1.23, volume = 14},
  {pool_address = "pool_beta", timestamp = 120, open = 0.40, high = 0.43, low = 0.39, close = 0.42, volume = 9},
  {pool_address = "pool_beta", timestamp = 240, open = 0.42, high = 0.44, low = 0.41, close = 0.43, volume = 11},
}

local literal = vector_tables.embedding_literal(4, 7)
assert(literal:sub(1, 1) == "[")
assert(literal:sub(-1) == "]")
assert(select(2, literal:gsub(",", "")) == 3)

local token_embeddings = vector_tables.build_token_embeddings(tokens, {token_embedding_dim = 8})
assert(#token_embeddings == 2)
assert(token_embeddings[1].embedding:sub(1, 1) == "[")
assert(token_embeddings[1].embedding ~= token_embeddings[2].embedding)

local pattern_embeddings = vector_tables.build_pattern_embeddings(pools, {pattern_embedding_dim = 6})
assert(#pattern_embeddings == 2)
assert(pattern_embeddings[1].embedding:sub(1, 1) == "[")
assert(pattern_embeddings[1].pair_name == "ALPHA/USDC")

local shape_embeddings = vector_tables.build_pattern_shape_embeddings(pools, price_history, {shape_embedding_dim = 6})
assert(#shape_embeddings == 2)
assert(shape_embeddings[1].embedding:sub(1, 1) == "[")
assert(shape_embeddings[1].candle_count > 0)

local fake = {
  queries = {},
}
function fake:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

local counts = vector_tables.seed(fake, {
  tokens = tokens,
  pools = pools,
  price_history = price_history,
  token_embedding_dim = 8,
  pattern_embedding_dim = 6,
  shape_embedding_dim = 6,
  insert_batch_size = 2,
})

assert(counts.tokens == 2)
assert(counts.pattern_embeddings == 2)
assert(counts.pattern_shape_embeddings == 2)

local joined = table.concat(fake.queries, "\n")
assert(joined:find("UPDATE tokens SET embedding = CASE address", 1, true))
assert(joined:find("INSERT INTO pattern_embeddings", 1, true))
assert(joined:find("INSERT INTO pattern_shape_embeddings", 1, true))
LUA

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_vector_companion_tables}"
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
  --history-hours=6 \
  --schema-mode=portable \
  --token-embedding-mode=synthetic \
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) > 0 FROM pattern_embeddings;
SELECT COUNT(*) > 0 FROM pattern_shape_embeddings;
SELECT COUNT(*) > 0 FROM tokens WHERE embedding IS NOT NULL;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
