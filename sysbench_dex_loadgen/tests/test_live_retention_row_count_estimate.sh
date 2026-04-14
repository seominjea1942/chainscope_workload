#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

package.preload["bit32"] = function()
  local bit32 = {}

  function bit32.band(a, b)
    return (a & b) & 0xFFFFFFFF
  end

  function bit32.bxor(a, b)
    return (a ~ b) & 0xFFFFFFFF
  end

  function bit32.bnot(a)
    return (~a) & 0xFFFFFFFF
  end

  function bit32.rshift(a, n)
    return (a >> n) & 0xFFFFFFFF
  end

  return bit32
end

local live_workload = require("live_workload")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local queries = {}
local pruned_batch
local con = {
  query_row = function(_, sql)
    queries[#queries + 1] = sql
    if sql:match("information_schema%.tables") then
      return "866878721"
    end
    error("unexpected exact count fallback")
  end,
}

local counts = live_workload.dispatch_write(con, {
  live_batch_size = 100,
  live_swap_inserts_per_sec = 8,
  live_swap_retention = 10000000,
  live_swap_retention_slack = 50000,
  live_swap_retention_delete_batch_size = 50000,
  live_swap_retention_check_interval_sec = 60,
  live_candle_active_pool_count = 250,
  live_candle_refresh_interval_sec = 300,
  live_pool_stats_refresh_interval_sec = 30,
  live_event_refresh_interval_sec = 60,
  live_event_batch_min = 5,
  live_event_batch_max = 10,
}, {
  rng = {
    integer = function()
      return 5
    end,
  },
  thread_id = 0,
  thread_count = 4,
  is_coordinator = true,
  last_swap_emit_at = 100,
  last_candle_refresh_at = 100,
  last_pool_stats_refresh_at = 100,
  last_event_refresh_at = 100,
  last_retention_check_at = 0,
}, {
  now_seconds = 160,
  history = {
    append_recent_swaps = function()
      return 0
    end,
    append_recent_candles = function()
      return 0
    end,
  },
  derive = {
    upsert_live_pool_stats = function()
      return 0
    end,
    append_live_events = function()
      return 0
    end,
    prune_swap_retention = function(_, _, excess_count)
      pruned_batch = excess_count
      return excess_count
    end,
  },
})

assert_same(1, #queries, "query count")
assert(queries[1]:match("information_schema%.tables"), "expected information_schema row estimate")
assert_same(50000, pruned_batch, "retention batch")
assert_same(50000, counts.pruned_rows, "pruned_rows")

print("ok")
EOF
