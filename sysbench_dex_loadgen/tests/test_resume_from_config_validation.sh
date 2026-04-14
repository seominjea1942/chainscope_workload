#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local config = require("config")

local base = {
  phase = "shard-prepare",
  profile = "validation",
  token_count = 64,
  pool_count = 96,
  swap_count = 2000,
  wallet_count = 500,
  event_count = 100,
  history_hours = 6,
  candle_interval_min = 30,
  shard_count = 2,
  shard_id = 0,
  run_id = "resume-config-test",
  insert_batch_size = 100,
  live_batch_size = 10,
  hot_pool_count = 12,
  warm_pool_count = 24,
  schema_mode = "portable",
  token_embedding_mode = "synthetic",
  embedding_batch_size = 16,
  write_ratio = 70,
  read_trending_mode = "light",
}

local shard_cfg = {}
for k, v in pairs(base) do
  shard_cfg[k] = v
end
shard_cfg.resume_from = "swaps"
config.validate(shard_cfg)

local bootstrap_cfg = {}
for k, v in pairs(base) do
  bootstrap_cfg[k] = v
end
bootstrap_cfg.phase = "bootstrap"
bootstrap_cfg.run_id = ""
bootstrap_cfg.resume_from = "swaps"

local ok_bootstrap, err_bootstrap = pcall(function()
  config.validate(bootstrap_cfg)
end)
assert(not ok_bootstrap, "expected resume-from=swaps to be rejected for bootstrap")
assert(string.find(err_bootstrap, "resume-from", 1, true), err_bootstrap)

local invalid_value_cfg = {}
for k, v in pairs(base) do
  invalid_value_cfg[k] = v
end
invalid_value_cfg.resume_from = "price-history"

local ok_invalid, err_invalid = pcall(function()
  config.validate(invalid_value_cfg)
end)
assert(not ok_invalid, "expected invalid resume-from value to be rejected")
assert(string.find(err_invalid, "resume-from", 1, true), err_invalid)

print("ok")
EOF
