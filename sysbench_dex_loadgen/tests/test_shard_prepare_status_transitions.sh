#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "status-test-run",
  shard_count = 8,
  shard_id = 3,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
}

local function make_prepare_state(mark_calls)
  return {
    ensure_run = function(_, _, _)
      return nil
    end,
    mark_shard = function(_, _, status)
      mark_calls[#mark_calls + 1] = status
    end,
  }
end

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

do
  local mark_calls = {}
  local counts = shard_prepare.run({}, cfg, {
    prepare_state = make_prepare_state(mark_calls),
    history = {
      load_pools_for_prepare = function()
        return {
          { address = "pool-a" },
          { address = "pool-b" },
        }
      end,
      seed_price_history = function()
        return 120
      end,
      seed_swaps = function()
        return 240
      end,
    },
  })

  assert_same("running", mark_calls[1], "success first status")
  assert_same("completed", mark_calls[2], "success second status")
  assert_same(2, counts.pool_count, "success pool_count")
  assert_same(120, counts.price_history_count, "success price_history_count")
  assert_same(240, counts.swap_count, "success swap_count")
end

do
  local mark_calls = {}
  local ok, err = pcall(function()
    shard_prepare.run({}, cfg, {
      prepare_state = make_prepare_state(mark_calls),
      history = {
        load_pools_for_prepare = function()
          return {
            { address = "pool-a" },
          }
        end,
        seed_price_history = function()
          error("injected history failure")
        end,
        seed_swaps = function()
          error("should not run after history failure")
        end,
      },
    })
  end)

  assert(not ok, "expected shard_prepare.run to surface history failure")
  assert(string.find(err, "injected history failure", 1, true), err)
  assert_same("running", mark_calls[1], "failure first status")
  assert_same("failed", mark_calls[2], "failure second status")
end

print("ok")
EOF
