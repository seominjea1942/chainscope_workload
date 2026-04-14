#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local calls = {}
local saved = {}

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "checkpoint-test-run",
  shard_count = 4,
  shard_id = 2,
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
    load_shard_checkpoint = function(_, _, stage)
      calls[#calls + 1] = "load_checkpoint:" .. tostring(stage)
      return {
        stage = stage,
        next_swap_index = 41,
        rng_state = 123456789,
      }
    end,
    save_shard_checkpoint = function(_, _, stage, next_swap_index, rng_state)
      saved[#saved + 1] = string.format("%s:%d:%d", tostring(stage), tonumber(next_swap_index) or 0, tonumber(rng_state) or 0)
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
      error("resume-from=swaps should skip seed_price_history")
    end,
    seed_swaps = function(_, _, active_cfg)
      calls[#calls + 1] = "seed_swaps"
      assert_same(41, active_cfg._swap_resume_index, "swap resume index")
      assert_same(123456789, active_cfg._swap_resume_rng_state, "swap resume rng_state")
      assert(type(active_cfg._swap_checkpoint_callback) == "function", "checkpoint callback missing")
      active_cfg._swap_checkpoint_callback(81, 987654321)
      return 40
    end,
  },
})

assert_same("status:running", calls[1], "call1")
assert_same("load_pools", calls[2], "call2")
assert_same("load_checkpoint:swaps", calls[3], "call3")
assert_same("seed_swaps", calls[4], "call4")
assert_same("status:completed", calls[5], "call5")
assert_same("swaps:81:987654321", saved[1], "saved checkpoint")
assert_same(2, counts.pool_count, "pool_count")
assert_same(0, counts.price_history_count, "price_history_count")
assert_same(40, counts.swap_count, "swap_count")

print("ok")
EOF
