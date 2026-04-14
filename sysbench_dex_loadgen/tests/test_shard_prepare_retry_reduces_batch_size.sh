#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "retry-batch-run",
  shard_count = 4,
  shard_id = 2,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
  insert_batch_size = 30000,
}

local observed = {}
local reconnect_cfg
local swap_attempts = 0

local counts = shard_prepare.run({name = "initial"}, cfg, {
  prepare_state = {
    ensure_run = function()
      return nil
    end,
    mark_shard = function()
      return nil
    end,
  },
  reconnect = function(_, retry_cfg, err)
    reconnect_cfg = retry_cfg
    observed[#observed + 1] = tostring(err)
    return {name = "retry-1"}
  end,
  history = {
    load_pools_for_prepare = function()
      return {
        { address = "pool-a" },
      }
    end,
    seed_price_history = function()
      return 0
    end,
    seed_swaps = function(_, _, active_cfg)
      swap_attempts = swap_attempts + 1
      observed[#observed + 1] = tonumber(active_cfg.insert_batch_size) or 0
      if swap_attempts == 1 then
        error("SQL error, errno = 2013, state = 'HY000': Lost connection to MySQL server during query")
      end
      return 123
    end,
  },
})

assert_same(2, swap_attempts, "swap_attempts")
assert(reconnect_cfg ~= nil, "reconnect_cfg should be captured")
assert_same("swaps", reconnect_cfg.resume_from, "resume_from")
assert_same(15000, reconnect_cfg.insert_batch_size, "reduced batch size")
assert_same(30000, observed[1], "initial batch size observed by seed_swaps")
assert(string.find(observed[2], "2013", 1, true), "retry error should mention 2013")
assert_same(15000, observed[3], "retry batch size observed by seed_swaps")
assert_same(123, counts.swap_count, "swap_count")

print("ok")
EOF
