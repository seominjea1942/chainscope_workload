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
  run_id = "retry-table-9004-run",
  shard_count = 4,
  shard_id = 2,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
  insert_batch_size = 30000,
}

local calls = {}
local swap_attempts = 0
local reconnect_calls = 0

local counts = shard_prepare.run({ name = "initial" }, cfg, {
  prepare_state = {
    ensure_run = function()
      return nil
    end,
    mark_shard = function(_, _, status)
      calls[#calls + 1] = "status:" .. status
    end,
  },
  reconnect = function(con, retry_cfg, err)
    reconnect_calls = reconnect_calls + 1
    calls[#calls + 1] = "reconnect:" .. tostring(con.name)
    assert_same("swaps", retry_cfg.resume_from, "retry cfg resume_from")
    assert_same(15000, retry_cfg.insert_batch_size, "reduced batch size")
    assert(string.find(err, "9004", 1, true), err)
    assert(string.find(err, "Resolve lock timeout", 1, true), err)
    return { name = "retry-" .. reconnect_calls }
  end,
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
      return 120
    end,
    seed_swaps = function(_, _, active_cfg)
      swap_attempts = swap_attempts + 1
      calls[#calls + 1] = "seed_swaps:" .. tostring(active_cfg.resume_from or "") .. ":" .. tostring(active_cfg.insert_batch_size or 0)
      if swap_attempts == 1 then
        error({
          errno = 9004,
          state = "HY000",
          message = "Resolve lock timeout",
        })
      end
      return 240
    end,
  },
})

assert_same(1, reconnect_calls, "reconnect_calls")
assert_same(2, swap_attempts, "swap_attempts")
assert_same("status:running", calls[1], "call1")
assert_same("load_pools", calls[2], "call2")
assert_same("seed_price_history", calls[3], "call3")
assert_same("seed_swaps::30000", calls[4], "call4")
assert_same("reconnect:initial", calls[5], "call5")
assert_same("status:running", calls[6], "call6")
assert_same("load_pools", calls[7], "call7")
assert_same("seed_swaps:swaps:15000", calls[8], "call8")
assert_same("status:completed", calls[9], "call9")
assert_same(2, counts.pool_count, "pool_count")
assert_same(120, counts.price_history_count, "price_history_count")
assert_same(240, counts.swap_count, "swap_count")

print("ok")
EOF
