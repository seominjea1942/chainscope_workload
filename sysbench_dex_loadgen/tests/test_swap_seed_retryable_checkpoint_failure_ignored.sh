#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

package.preload["bit32"] = package.preload["bit32"] or function()
  return {
    band = function(a, b)
      return (a & b) & 0xFFFFFFFF
    end,
    bxor = function(a, b)
      return (a ~ b) & 0xFFFFFFFF
    end,
    bnot = function(a)
      return (~a) & 0xFFFFFFFF
    end,
    rshift = function(a, b)
      return (a >> b) & 0xFFFFFFFF
    end,
  }
end

local history = require("history")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local pools = {
  {
    address = "pool-a",
    dex = "Raydium",
    price_usd = 1.25,
    volume_24h = 120000,
    liquidity_usd = 900000,
    price_change_24h = 4.2,
    heat_score = 0.95,
    home_shard = 0,
  },
  {
    address = "pool-b",
    dex = "Orca",
    price_usd = 0.15,
    volume_24h = 45000,
    liquidity_usd = 300000,
    price_change_24h = -7.3,
    heat_score = 0.62,
    home_shard = 0,
  },
}

local con = {
  queries = {},
  query = function(self, sql)
    self.queries[#self.queries + 1] = sql
    return true
  end,
}

local checkpoint_calls = 0
local inserted = history.seed_swaps(con, pools, {
  phase = "shard-prepare",
  run_id = "retryable-checkpoint-ignore-run",
  shard_count = 1,
  shard_id = 0,
  seed = 424242,
  swap_count = 4,
  wallet_count = 8,
  history_hours = 6,
  candle_interval_min = 5,
  insert_batch_size = 2,
  hot_pool_ratio = 0.2,
  top_pool_volume_share = 0.6,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
  _swap_checkpoint_callback = function(next_swap_index)
    checkpoint_calls = checkpoint_calls + 1
    if checkpoint_calls == 1 then
      error(string.format(
        "SQL error, errno = 2013, state = 'HY000': Lost connection to MySQL server during query (next=%d)",
        tonumber(next_swap_index) or 0
      ))
    end
  end,
})

assert_same(4, inserted, "inserted")
assert_same(2, checkpoint_calls, "checkpoint_calls")
assert_same(2, #con.queries, "query count")

print("ok")
EOF
