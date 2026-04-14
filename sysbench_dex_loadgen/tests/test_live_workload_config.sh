#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

sysbench = {
  opt = {
    profile = "tiny",
  },
  cmdline = {
    argv = {},
  },
}

local config = require("config")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local function assert_fails(fn, needle)
  local ok, err = pcall(fn)
  assert(not ok, "expected validation to fail")
  assert(string.find(tostring(err), needle, 1, true), string.format("expected error containing %s, got %s", needle, tostring(err)))
end

local cfg = config.resolve()

assert_same(8, cfg.live_swap_inserts_per_sec, "live_swap_inserts_per_sec")
assert_same(10000000, cfg.live_swap_retention, "live_swap_retention")
assert_same(50000, cfg.live_swap_retention_slack, "live_swap_retention_slack")
assert_same(60, cfg.live_swap_retention_check_interval_sec, "live_swap_retention_check_interval_sec")
assert_same(250, cfg.live_candle_active_pool_count, "live_candle_active_pool_count")
assert_same(300, cfg.live_candle_refresh_interval_sec, "live_candle_refresh_interval_sec")
assert_same(30, cfg.live_pool_stats_refresh_interval_sec, "live_pool_stats_refresh_interval_sec")
assert_same(60, cfg.live_event_refresh_interval_sec, "live_event_refresh_interval_sec")
assert_same(5, cfg.live_event_batch_min, "live_event_batch_min")
assert_same(10, cfg.live_event_batch_max, "live_event_batch_max")
assert_same(25, cfg.read_pool_detail_weight, "read_pool_detail_weight")
assert_same(10, cfg.read_aggregation_weight, "read_aggregation_weight")
assert_same(35, cfg.read_trending_weight, "read_trending_weight")
assert_same(20, cfg.read_candles_weight, "read_candles_weight")
assert_same(10, cfg.read_search_weight, "read_search_weight")

config.validate(cfg)

local invalid_batch_cfg = {}
for k, v in pairs(cfg) do
  invalid_batch_cfg[k] = v
end
invalid_batch_cfg.live_event_batch_min = 9
invalid_batch_cfg.live_event_batch_max = 4
assert_fails(function()
  config.validate(invalid_batch_cfg)
end, "live-event-batch-max must be >= live-event-batch-min")

local invalid_retention_cfg = {}
for k, v in pairs(cfg) do
  invalid_retention_cfg[k] = v
end
invalid_retention_cfg.live_swap_retention = 0
assert_fails(function()
  config.validate(invalid_retention_cfg)
end, "live-swap-retention must be > 0")

print("ok")
EOF
