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

local state = live_workload.build_state({
  seed = 1,
  token_count = 10,
  pool_count = 10,
  wallet_count = 20,
  live_batch_size = 100,
  hot_pool_ratio = 0.15,
  top_pool_volume_share = 0.60,
  whale_wallet_ratio = 0.02,
  bot_wallet_ratio = 0.08,
  candle_interval_min = 5,
  live_candle_refresh_interval_sec = 300,
  live_pool_stats_refresh_interval_sec = 30,
  live_event_refresh_interval_sec = 60,
  live_swap_retention_check_interval_sec = 60,
}, 0, nil, {
  now_seconds = 12345,
  thread_count = 4,
})

assert_same(12345, state.last_retention_check_at, "initial retention schedule")
assert_same(12344, state.last_swap_emit_at, "initial swap schedule")
assert_same(12345, state.last_candle_refresh_at, "initial candle refresh schedule")
assert_same(12345, state.last_pool_stats_refresh_at, "initial pool stats refresh schedule")
assert_same(12345, state.last_event_refresh_at, "initial event refresh schedule")
assert_same(4, state.thread_count, "thread_count")

print("ok")
EOF
