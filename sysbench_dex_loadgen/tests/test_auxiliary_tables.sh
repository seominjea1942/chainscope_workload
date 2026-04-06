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

local auxiliary = require("auxiliary")
local json = require("json")

local pools = {
  {
    address = "pool_alpha",
    dex = "Orca",
    token_base_address = "token_alpha",
    token_base_symbol = "ALPHA",
    token_quote_address = "token_usdc",
    token_quote_symbol = "USDC",
    price_usd = 1.25,
    volume_24h = 1200,
    liquidity_usd = 5400,
    txns_5m_buys = 3,
    txns_5m_sells = 1,
    txns_1h_buys = 12,
    txns_1h_sells = 8,
    txns_24h_buys = 99,
    txns_24h_sells = 74,
    price_change_24h = 4.5,
  },
  {
    address = "pool_beta",
    dex = "Raydium",
    token_base_address = "token_beta",
    token_base_symbol = "BETA",
    token_quote_address = "token_usdc",
    token_quote_symbol = "USDC",
    price_usd = 0.42,
    volume_24h = 640,
    liquidity_usd = 2200,
    txns_5m_buys = 2,
    txns_5m_sells = 2,
    txns_1h_buys = 9,
    txns_1h_sells = 11,
    txns_24h_buys = 40,
    txns_24h_sells = 45,
    price_change_24h = -3.25,
  },
}

local price_history = {
  {pool_address = "pool_alpha", timestamp = 100, open = 1.10, high = 1.20, low = 1.05, close = 1.15, volume = 12},
  {pool_address = "pool_alpha", timestamp = 200, open = 1.15, high = 1.25, low = 1.10, close = 1.23, volume = 14},
  {pool_address = "pool_beta", timestamp = 120, open = 0.40, high = 0.43, low = 0.39, close = 0.42, volume = 9},
}

local swap_transactions = {
  {signature = "swap_1", timestamp = 100, pool_address = "pool_alpha", dex = "Orca", side = "buy", base_amount = 10, quote_amount = 12.3, usd_value = 12.3, trader_wallet = "wallet_1"},
  {signature = "swap_2", timestamp = 200, pool_address = "pool_alpha", dex = "Orca", side = "sell", base_amount = 5, quote_amount = 6.1, usd_value = 6.1, trader_wallet = "wallet_2"},
  {signature = "swap_3", timestamp = 300, pool_address = "pool_beta", dex = "Raydium", side = "buy", base_amount = 8, quote_amount = 3.3, usd_value = 3.3, trader_wallet = "wallet_1"},
}

local seeded = {
  tokens = {
    {address = "token_alpha", symbol = "ALPHA", name = "Alpha", logo_url = "https://example.invalid/a.png", created_at = "2026-03-31 00:00:00"},
    {address = "token_beta", symbol = "BETA", name = "Beta", logo_url = "https://example.invalid/b.png", created_at = "2026-03-31 00:00:00"},
    {address = "token_usdc", symbol = "USDC", name = "USD Coin", logo_url = "https://example.invalid/u.png", created_at = "2026-03-31 00:00:00"},
  },
  pools = pools,
  price_history = price_history,
  swaps = swap_transactions,
}

local snapshots = auxiliary.build_pool_snapshots(seeded.pools, seeded.price_history, {snapshot_interval_min = 15})
assert(#snapshots == 2)
assert(snapshots[1].pool_address == "pool_alpha")
assert(snapshots[1].snapshot_time == 200000)
assert(snapshots[1].price_usd == 1.23)

local metrics = auxiliary.build_performance_metrics(seeded)
assert(#metrics >= 4)

local templates = auxiliary.build_event_templates(seeded)
assert(#templates >= 2)
assert(templates[1].event_type ~= nil)

local cache_rows = auxiliary.build_api_cache(seeded)
assert(#cache_rows >= 2)
assert(cache_rows[1].cache_key ~= nil)
assert(type(json.decode(cache_rows[1].value)) == "table")

local fake = {
  queries = {},
}
function fake:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

local counts = auxiliary.seed(fake, seeded)
assert(counts.pool_snapshots == #snapshots)
assert(counts.performance_metrics == #metrics)
assert(counts.event_templates == #templates)
assert(counts.api_cache == #cache_rows)

local joined = table.concat(fake.queries, "\n")
assert(joined:find("INSERT INTO pool_snapshots", 1, true))
assert(joined:find("INSERT INTO performance_metrics", 1, true))
assert(joined:find("INSERT INTO event_templates", 1, true))
assert(joined:find("INSERT INTO api_cache", 1, true))
LUA

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TIDB_DB:-chainscope_auxiliary_tables}"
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
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) > 0 FROM pool_snapshots;
SELECT COUNT(*) > 0 FROM performance_metrics;
SELECT COUNT(*) > 0 FROM event_templates;
SELECT COUNT(*) > 0 FROM api_cache;
SQL
))

test "${results[0]}" = "1"
test "${results[1]}" = "1"
test "${results[2]}" = "1"
test "${results[3]}" = "1"
