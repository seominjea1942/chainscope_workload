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

local function make_con()
  return {
    queries = {},
    query = function(self, sql)
      self.queries[#self.queries + 1] = sql
      return true
    end,
  }
end

local function extract_values(sql)
  local values = sql:match("VALUES%s+(.+)%s+ON DUPLICATE KEY UPDATE")
  if not values then
    values = sql:match("VALUES%s+(.+)$")
  end
  assert(values, "failed to extract VALUES clause")
  local rows = {}
  for row in values:gmatch("%b()") do
    rows[#rows + 1] = row
  end
  return rows
end

local function flatten_rows(queries)
  local rows = {}
  for _, sql in ipairs(queries) do
    local values = extract_values(sql)
    for _, row in ipairs(values) do
      rows[#rows + 1] = row
    end
  end
  return rows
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
  {
    address = "pool-c",
    dex = "Pumpfun",
    price_usd = 0.0045,
    volume_24h = 8000,
    liquidity_usd = 120000,
    price_change_24h = 18.0,
    heat_score = 0.51,
    home_shard = 0,
  },
}

local base_cfg = {
  phase = "shard-prepare",
  run_id = "swap-checkpoint-run",
  shard_count = 1,
  shard_id = 0,
  seed = 24681357,
  swap_count = 12,
  wallet_count = 10,
  history_hours = 6,
  candle_interval_min = 5,
  insert_batch_size = 4,
  hot_pool_ratio = 0.2,
  top_pool_volume_share = 0.6,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
}

local full_con = make_con()
local full_checkpoints = {}
local full_count = history.seed_swaps(full_con, pools, {
  phase = base_cfg.phase,
  run_id = base_cfg.run_id,
  shard_count = base_cfg.shard_count,
  shard_id = base_cfg.shard_id,
  seed = base_cfg.seed,
  swap_count = base_cfg.swap_count,
  wallet_count = base_cfg.wallet_count,
  history_hours = base_cfg.history_hours,
  candle_interval_min = base_cfg.candle_interval_min,
  insert_batch_size = base_cfg.insert_batch_size,
  hot_pool_ratio = base_cfg.hot_pool_ratio,
  top_pool_volume_share = base_cfg.top_pool_volume_share,
  whale_wallet_ratio = base_cfg.whale_wallet_ratio,
  bot_wallet_ratio = base_cfg.bot_wallet_ratio,
  _swap_checkpoint_callback = function(next_swap_index, rng_state)
    full_checkpoints[#full_checkpoints + 1] = {
      next_swap_index = next_swap_index,
      rng_state = rng_state,
    }
  end,
})

assert_same(12, full_count, "full swap_count")
assert_same(3, #full_checkpoints, "checkpoint call count")
assert_same(5, full_checkpoints[1].next_swap_index, "checkpoint after first batch")
assert_same(9, full_checkpoints[2].next_swap_index, "checkpoint after second batch")
assert_same(13, full_checkpoints[3].next_swap_index, "checkpoint after final batch")

local full_rows = flatten_rows(full_con.queries)
assert_same(12, #full_rows, "full rows")

local resume_con = make_con()
local resume_count = history.seed_swaps(resume_con, pools, {
  phase = base_cfg.phase,
  run_id = base_cfg.run_id,
  shard_count = base_cfg.shard_count,
  shard_id = base_cfg.shard_id,
  seed = base_cfg.seed,
  swap_count = base_cfg.swap_count,
  wallet_count = base_cfg.wallet_count,
  history_hours = base_cfg.history_hours,
  candle_interval_min = base_cfg.candle_interval_min,
  insert_batch_size = base_cfg.insert_batch_size,
  hot_pool_ratio = base_cfg.hot_pool_ratio,
  top_pool_volume_share = base_cfg.top_pool_volume_share,
  whale_wallet_ratio = base_cfg.whale_wallet_ratio,
  bot_wallet_ratio = base_cfg.bot_wallet_ratio,
  _swap_resume_index = full_checkpoints[2].next_swap_index,
  _swap_resume_rng_state = full_checkpoints[2].rng_state,
})

assert_same(4, resume_count, "resume swap_count")

local resume_rows = flatten_rows(resume_con.queries)
assert_same(4, #resume_rows, "resume rows")
for index = 1, #resume_rows do
  assert_same(full_rows[8 + index], resume_rows[index], "resume row " .. tostring(index))
end

print("ok")
EOF
