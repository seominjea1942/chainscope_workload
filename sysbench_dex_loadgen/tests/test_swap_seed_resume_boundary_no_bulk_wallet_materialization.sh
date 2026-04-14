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

local real_random = require("random")
local real_identity = require("synthetic_identity")

local wallet_address_calls = 0
local weighted_picker_calls = 0

package.loaded["history"] = nil
package.loaded["random"] = {
  new = real_random.new,
  find_weighted_index = real_random.find_weighted_index,
  build_weighted_picker = function(items, weight_fn)
    weighted_picker_calls = weighted_picker_calls + 1
    return real_random.build_weighted_picker(items, weight_fn)
  end,
}
package.loaded["synthetic_identity"] = {
  wallet_address = function(index, salt)
    wallet_address_calls = wallet_address_calls + 1
    return real_identity.wallet_address(index, salt)
  end,
  transaction_signature = real_identity.transaction_signature,
}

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
  query = function()
    return true
  end,
}

local inserted = history.seed_swaps(con, pools, {
  phase = "shard-prepare",
  run_id = "resume-boundary-no-bulk-wallets-run",
  shard_count = 1,
  shard_id = 0,
  seed = 818181,
  swap_count = 1002,
  wallet_count = 1000,
  history_hours = 6,
  candle_interval_min = 5,
  insert_batch_size = 4,
  hot_pool_ratio = 0.2,
  top_pool_volume_share = 0.6,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
  _swap_resume_index = 999,
  _swap_resume_rng_state = 123456,
})

assert_same(4, inserted, "inserted")
assert_same(1, weighted_picker_calls, "weighted picker calls")
assert(wallet_address_calls <= 4, string.format("expected no bulk wallet materialization, got %d address builds", wallet_address_calls))

print("ok")
EOF
