#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local calls = {}

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "resume-test-run",
  shard_count = 4,
  shard_id = 1,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
  resume_from = "swaps",
}

local counts = shard_prepare.run({}, cfg, {
  prepare_state = {
    ensure_run = function()
      return nil
    end,
    mark_shard = function(_, _, status)
      calls[#calls + 1] = "status:" .. status
    end,
  },
  history = {
    load_pools_for_prepare = function()
      calls[#calls + 1] = "load_pools"
      return {
        { address = "pool-a" },
        { address = "pool-b" },
      }
    end,
    seed_price_history = function()
      calls[#calls + 1] = "seed_price_history"
      error("resume-from=swaps should skip seed_price_history")
    end,
    seed_swaps = function()
      calls[#calls + 1] = "seed_swaps"
      return 240
    end,
  },
})

assert_same("status:running", calls[1], "first call")
assert_same("load_pools", calls[2], "second call")
assert_same("seed_swaps", calls[3], "third call")
assert_same("status:completed", calls[4], "fourth call")
assert_same(2, counts.pool_count, "pool_count")
assert_same(0, counts.price_history_count, "price_history_count")
assert_same(240, counts.swap_count, "swap_count")

print("ok")
EOF
