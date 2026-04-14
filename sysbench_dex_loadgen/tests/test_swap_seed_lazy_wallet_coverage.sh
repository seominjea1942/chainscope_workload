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
local wallet_picker_calls = 0
local pool_picker_calls = 0

package.loaded["history"] = nil
package.loaded["random"] = {
  new = real_random.new,
  find_weighted_index = real_random.find_weighted_index,
  build_weighted_picker = function(items, weight_fn)
    local first = items[1] or {}
    if first.persona ~= nil then
      wallet_picker_calls = wallet_picker_calls + 1
    else
      pool_picker_calls = pool_picker_calls + 1
    end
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
  run_id = "lazy-wallet-coverage-run",
  shard_count = 1,
  shard_id = 0,
  seed = 24680,
  swap_count = 4,
  wallet_count = 10,
  history_hours = 6,
  candle_interval_min = 5,
  insert_batch_size = 2,
  hot_pool_ratio = 0.2,
  top_pool_volume_share = 0.6,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
})

assert_same(4, inserted, "inserted")
assert_same(1, pool_picker_calls, "pool picker calls")
assert_same(0, wallet_picker_calls, "wallet picker calls")
assert_same(4, wallet_address_calls, "wallet address calls")

print("ok")
EOF
