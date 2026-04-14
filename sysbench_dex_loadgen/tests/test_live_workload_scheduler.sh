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

local calls = {}
local cfg = {
  live_batch_size = 100,
  live_swap_inserts_per_sec = 8,
  live_swap_retention = 10000000,
  live_swap_retention_slack = 50000,
  live_swap_retention_check_interval_sec = 60,
  live_candle_active_pool_count = 250,
  live_candle_refresh_interval_sec = 300,
  live_pool_stats_refresh_interval_sec = 30,
  live_event_refresh_interval_sec = 60,
  live_event_batch_min = 5,
  live_event_batch_max = 10,
}

local coordinator_state = {
  rng = {
    integer = function(_, min_value, max_value)
      assert_same(5, min_value, "event batch min")
      assert_same(10, max_value, "event batch max")
      return 7
    end,
  },
  thread_id = 0,
  thread_count = 4,
  is_coordinator = true,
  last_swap_emit_at = 90,
  last_candle_refresh_at = 0,
  last_pool_stats_refresh_at = 0,
  last_event_refresh_at = 0,
  last_retention_check_at = 0,
}

local con = {}

local counts = live_workload.dispatch_write(con, cfg, coordinator_state, {
  now_seconds = 120,
  history = {
    append_recent_swaps = function(_, _, state)
      calls[#calls + 1] = "swaps:" .. tostring(state.swap_batch_size)
      return state.swap_batch_size
    end,
    append_recent_candles = function(_, _, state, requested_pool_count)
      calls[#calls + 1] = "candles:" .. tostring(requested_pool_count)
      return requested_pool_count
    end,
  },
  derive = {
    upsert_live_pool_stats = function()
      calls[#calls + 1] = "pool_stats"
      return 1290
    end,
    append_live_events = function(_, _, _, event_count)
      calls[#calls + 1] = "events:" .. tostring(event_count)
      return event_count
    end,
    prune_swap_retention = function(_, _, excess_count)
      calls[#calls + 1] = "retention:" .. tostring(excess_count)
      return excess_count
    end,
  },
  get_swap_row_count = function()
    return 10070000
  end,
})

assert_same("swaps:60", calls[1], "call1")
assert_same("candles:250", calls[2], "call2")
assert_same("pool_stats", calls[3], "call3")
assert_same("events:7", calls[4], "call4")
assert_same("retention:20000", calls[5], "call5")
assert_same(60, counts.swap_rows, "swap_rows")
assert_same(250, counts.candle_rows, "candle_rows")
assert_same(1290, counts.pool_stats_rows, "pool_stats_rows")
assert_same(7, counts.event_rows, "event_rows")
assert_same(20000, counts.pruned_rows, "pruned_rows")
assert_same(6, counts.write_statements, "write_statements")

local capped_calls = {}
local capped_counts = live_workload.dispatch_write(con, {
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
  rng = coordinator_state.rng,
  thread_id = 0,
  thread_count = 4,
  is_coordinator = true,
  last_swap_emit_at = 120,
  last_candle_refresh_at = 120,
  last_pool_stats_refresh_at = 120,
  last_event_refresh_at = 120,
  last_retention_check_at = 0,
}, {
  now_seconds = 180,
  history = {
    append_recent_swaps = function(_, _, state)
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
      capped_calls[#capped_calls + 1] = excess_count
      return excess_count
    end,
  },
  get_swap_row_count = function()
    return 868916301
  end,
})

assert_same(50000, capped_calls[1], "capped retention batch")
assert_same(50000, capped_counts.pruned_rows, "capped pruned_rows")

local non_coordinator_calls = {}
local non_coordinator_state = {
  rng = coordinator_state.rng,
  thread_id = 2,
  thread_count = 4,
  is_coordinator = false,
  last_swap_emit_at = 110,
  last_candle_refresh_at = 0,
  last_pool_stats_refresh_at = 0,
  last_event_refresh_at = 0,
  last_retention_check_at = 0,
}

local non_coordinator_counts = live_workload.dispatch_write(con, cfg, non_coordinator_state, {
  now_seconds = 120,
  history = {
    append_recent_swaps = function(_, _, state)
      non_coordinator_calls[#non_coordinator_calls + 1] = "swaps:" .. tostring(state.swap_batch_size)
      return state.swap_batch_size
    end,
    append_recent_candles = function()
      error("non coordinator should not refresh candles")
    end,
  },
  derive = {
    upsert_live_pool_stats = function()
      error("non coordinator should not refresh pool stats")
    end,
    append_live_events = function()
      error("non coordinator should not append events")
    end,
    prune_swap_retention = function()
      error("non coordinator should not prune retention")
    end,
  },
  get_swap_row_count = function()
    error("non coordinator should not count swaps")
  end,
})

assert_same("swaps:20", non_coordinator_calls[1], "non coordinator call1")
assert_same(20, non_coordinator_counts.swap_rows, "non coordinator swap_rows")
assert_same(0, non_coordinator_counts.candle_rows, "non coordinator candle_rows")
assert_same(0, non_coordinator_counts.pool_stats_rows, "non coordinator pool_stats_rows")
assert_same(0, non_coordinator_counts.event_rows, "non coordinator event_rows")
assert_same(0, non_coordinator_counts.pruned_rows, "non coordinator pruned_rows")
assert_same(1, non_coordinator_counts.write_statements, "non coordinator write_statements")

print("ok")
EOF
