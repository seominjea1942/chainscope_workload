#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/result.txt"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

package.preload["bit32"] = function()
  local bit32 = {}

  function bit32.band(a, b)
    return (a & b) & 0xFFFFFFFF
  end

  function bit32.bxor(a, b)
    return (a ~ b) & 0xFFFFFFFF
  end

  function bit32.bnot(a)
    return (~a) & 0xFFFFFFFF
  end

  function bit32.rshift(a, n)
    return (a >> n) & 0xFFFFFFFF
  end

  return bit32
end

local history = require("history")
local random = require("random")

local function assert_positive_amounts(sql)
  local matches = 0
  for base_amount, quote_amount in sql:gmatch("'[a-z]+'%s*,%s*([%d%.%-]+),%s*([%d%.%-]+),%s*[%d%.%-]+,%s*'") do
    matches = matches + 1
    assert(tonumber(base_amount) > 0, "base_amount must stay positive after formatting")
    assert(tonumber(quote_amount) > 0, "quote_amount must stay positive after formatting")
  end
  assert(matches > 0, "expected at least one generated swap row")
end

local seed_sql = {}
local seed_con = {}
function seed_con:query(sql)
  seed_sql[#seed_sql + 1] = sql
  return true
end

history.seed_swaps(seed_con, {
  {
    address = "pool_guardrail",
    dex = "Raydium",
    price_usd = 1e20,
    liquidity_usd = 1500,
    volume_24h = 250,
    price_change_24h = 0,
    heat_score = 0.2,
    volatility_hint = 0.2,
  },
}, {
  swap_count = 12,
  wallet_count = 12,
  whale_wallet_ratio = 0.1,
  bot_wallet_ratio = 0.1,
  insert_batch_size = 32,
  seed = 1,
  history_hours = 6,
  candle_interval_min = 5,
})

assert_positive_amounts(table.concat(seed_sql, "\n"))

local live_sql = {}
local live_con = {}
function live_con:query(sql)
  live_sql[#live_sql + 1] = sql
  return true
end

local live_state = {
  rng = random.new(7),
  pools = {
    {
      address = "pool_guardrail_live",
      dex = "Raydium",
      price_usd = 1e20,
      liquidity_usd = 1500,
      volume_24h = 250,
      price_change_24h = 0,
      heat_score = 0.2,
      volatility_hint = 0.2,
    },
  },
  wallets = {
    {
      address = "wallet_guardrail",
      persona = "retail",
      activity_weight = 1.0,
      size_multiplier = 1.0,
      buy_bias = 0.5,
    },
  },
  session_id = "guardrail",
  thread_id = 0,
  tx_counter = 0,
  swap_batch_size = 6,
}

live_state.pool_picker = function()
  return live_state.pools[1]
end

live_state.wallet_picker = function()
  return live_state.wallets[1]
end

history.append_recent_swaps(live_con, {
  candle_interval_min = 5,
}, live_state)

assert_positive_amounts(table.concat(live_sql, "\n"))
print("ok")
EOF

grep -q '^ok$' "$tmpdir/result.txt"
