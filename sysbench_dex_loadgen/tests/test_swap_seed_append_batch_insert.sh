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

local function extract_rows(sql)
  local values = sql:match("VALUES%s+(.+)$")
  assert(values, "failed to extract VALUES clause")
  local rows = {}
  for row in values:gmatch("%b()") do
    rows[#rows + 1] = row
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
}

local cfg = {
  phase = "shard-prepare",
  run_id = "append-batch-run",
  shard_count = 1,
  shard_id = 0,
  seed = 24681357,
  swap_count = 8,
  wallet_count = 10,
  history_hours = 6,
  candle_interval_min = 5,
  insert_batch_size = 4,
  hot_pool_ratio = 0.2,
  top_pool_volume_share = 0.6,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
}

local first_con = make_con()
local checkpoints = {}
local first_count, first_next_rng_state, first_next_index = history.seed_swaps(first_con, pools, {
  phase = cfg.phase,
  run_id = cfg.run_id,
  shard_count = cfg.shard_count,
  shard_id = cfg.shard_id,
  seed = cfg.seed,
  swap_count = cfg.swap_count,
  wallet_count = cfg.wallet_count,
  history_hours = cfg.history_hours,
  candle_interval_min = cfg.candle_interval_min,
  insert_batch_size = cfg.insert_batch_size,
  hot_pool_ratio = cfg.hot_pool_ratio,
  top_pool_volume_share = cfg.top_pool_volume_share,
  whale_wallet_ratio = cfg.whale_wallet_ratio,
  bot_wallet_ratio = cfg.bot_wallet_ratio,
  _swap_checkpoint_callback = function(next_swap_index, rng_state)
    checkpoints[#checkpoints + 1] = {
      next_swap_index = next_swap_index,
      rng_state = rng_state,
    }
  end,
})

assert_same(8, first_count, "full row count")
assert_same(2, #checkpoints, "checkpoint count")
assert(type(checkpoints[1].rng_state) == "number", "first checkpoint rng_state should be numeric")
assert(type(first_next_rng_state) == "number", "full next_rng_state should be numeric")
assert_same(9, first_next_index, "full next index")

local resume_con = make_con()
local resume_count, resume_next_rng_state, resume_next_index = history.seed_swaps(resume_con, pools, {
  phase = cfg.phase,
  run_id = cfg.run_id,
  shard_count = cfg.shard_count,
  shard_id = cfg.shard_id,
  seed = cfg.seed,
  swap_count = cfg.swap_count,
  wallet_count = cfg.wallet_count,
  history_hours = cfg.history_hours,
  candle_interval_min = cfg.candle_interval_min,
  insert_batch_size = cfg.insert_batch_size,
  hot_pool_ratio = cfg.hot_pool_ratio,
  top_pool_volume_share = cfg.top_pool_volume_share,
  whale_wallet_ratio = cfg.whale_wallet_ratio,
  bot_wallet_ratio = cfg.bot_wallet_ratio,
  _swap_resume_index = 5,
  _swap_resume_rng_state = checkpoints[1].rng_state,
  _swap_end_index = 8,
})

assert_same(4, resume_count, "resume count")
assert(type(resume_next_rng_state) == "number", "resume next_rng_state should be numeric")
assert_same(9, resume_next_index, "resume next index")
assert_same(1, #resume_con.queries, "resume query count")
assert(string.find(resume_con.queries[1], "INSERT INTO swap_transactions", 1, true), "expected pure insert")
assert(
  string.find(resume_con.queries[1], "ON DUPLICATE KEY UPDATE", 1, true) == nil,
  "append batch insert must not use duplicate-key update"
)

local rows = extract_rows(resume_con.queries[1])
assert_same(4, #rows, "resume inserted rows")

print("ok")
EOF
