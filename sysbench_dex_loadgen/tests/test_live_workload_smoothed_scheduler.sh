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
  live_swap_retention_check_interval_sec = 3600,
  live_candle_active_pool_count = 800,
  live_candle_refresh_interval_sec = 300,
  live_candle_shard_interval_sec = 5,
  live_pool_stats_refresh_interval_sec = 30,
  live_pool_stats_shard_interval_sec = 5,
  live_event_refresh_interval_sec = 5,
  live_event_batch_min = 4,
  live_event_batch_max = 8,
}

local coordinator_state = {
  rng = {
    integer = function(_, min_value, max_value)
      assert_same(4, min_value, "event batch min")
      assert_same(8, max_value, "event batch max")
      return 6
    end,
  },
  thread_id = 0,
  thread_count = 4,
  is_coordinator = true,
  last_swap_emit_at = 6,
  last_candle_refresh_at = 1,
  last_candle_shard_at = 1,
  last_pool_stats_refresh_at = 1,
  last_pool_stats_shard_at = 1,
  last_event_refresh_at = 1,
  last_retention_check_at = 1,
  candle_shard_cursor = 0,
  pool_stats_shard_cursor = 0,
}

local counts = live_workload.dispatch_write({}, cfg, coordinator_state, {
  now_seconds = 6,
  history = {
    append_recent_swaps = function(_, _, state)
      calls[#calls + 1] = "swaps:" .. tostring(state.swap_batch_size)
      return 0
    end,
    append_recent_candles = function()
      error("legacy full candle refresh should not be called")
    end,
    append_recent_candles_shard = function(_, _, _, total_pool_count, shard_count, shard_index)
      calls[#calls + 1] = string.format("candles:%d:%d:%d", total_pool_count, shard_count, shard_index)
      return 14
    end,
  },
  derive = {
    upsert_live_pool_stats = function()
      error("legacy full pool stats refresh should not be called")
    end,
    upsert_live_pool_stats_shard = function(_, shard_index, shard_count)
      calls[#calls + 1] = string.format("pool_stats:%d:%d", shard_index, shard_count)
      return 21622
    end,
    append_live_events = function(_, _, _, event_count)
      calls[#calls + 1] = "events:" .. tostring(event_count)
      return event_count
    end,
    prune_swap_retention = function()
      error("retention prune should not run in this scheduler case")
    end,
  },
  get_swap_row_count = function()
    return 10000000
  end,
})

assert_same("candles:800:60:0", calls[1], "call1")
assert_same("pool_stats:0:6", calls[2], "call2")
assert_same("events:6", calls[3], "call3")
assert_same(14, counts.candle_rows, "candle_rows")
assert_same(21622, counts.pool_stats_rows, "pool_stats_rows")
assert_same(6, counts.event_rows, "event_rows")
assert_same(4, counts.write_statements, "write_statements")
assert_same(1, coordinator_state.candle_shard_cursor, "candle_shard_cursor")
assert_same(1, coordinator_state.pool_stats_shard_cursor, "pool_stats_shard_cursor")

local second_calls = {}
local second_counts = live_workload.dispatch_write({}, cfg, coordinator_state, {
  now_seconds = 11,
  history = {
    append_recent_swaps = function()
      return 0
    end,
    append_recent_candles = function()
      error("legacy full candle refresh should not be called on second tick")
    end,
    append_recent_candles_shard = function(_, _, _, total_pool_count, shard_count, shard_index)
      second_calls[#second_calls + 1] = string.format("candles:%d:%d:%d", total_pool_count, shard_count, shard_index)
      return 14
    end,
  },
  derive = {
    upsert_live_pool_stats = function()
      error("legacy full pool stats refresh should not be called on second tick")
    end,
    upsert_live_pool_stats_shard = function(_, shard_index, shard_count)
      second_calls[#second_calls + 1] = string.format("pool_stats:%d:%d", shard_index, shard_count)
      return 21621
    end,
    append_live_events = function(_, _, _, event_count)
      second_calls[#second_calls + 1] = "events:" .. tostring(event_count)
      return event_count
    end,
    prune_swap_retention = function()
      error("retention prune should not run on second tick")
    end,
  },
  get_swap_row_count = function()
    return 10000000
  end,
})

assert_same("candles:800:60:1", second_calls[1], "second call1")
assert_same("pool_stats:1:6", second_calls[2], "second call2")
assert_same("events:6", second_calls[3], "second call3")
assert_same(14, second_counts.candle_rows, "second candle_rows")
assert_same(21621, second_counts.pool_stats_rows, "second pool_stats_rows")
assert_same(6, second_counts.event_rows, "second event_rows")

print("ok")
EOF
