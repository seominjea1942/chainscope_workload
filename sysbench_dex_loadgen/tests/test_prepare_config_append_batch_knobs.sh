#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

sysbench = {
  opt = {
    profile = "validation",
    phase = "shard-prepare",
    run_id = "append-batch-knobs-run",
    shard_count = 32,
    shard_id = 7,
    swap_append_initial_batch_size = 30000,
    swap_append_min_batch_size = 5000,
  },
  cmdline = {
    argv = {
      "--profile=validation",
      "--phase=shard-prepare",
      "--run-id=append-batch-knobs-run",
      "--shard-count=32",
      "--shard-id=7",
      "--swap-append-initial-batch-size=30000",
      "--swap-append-min-batch-size=5000",
    },
  },
}

local config = require("config")

local cfg = config.resolve()

assert(cfg.swap_append_initial_batch_size == 30000, string.format(
  "expected swap_append_initial_batch_size=30000, got %s",
  tostring(cfg.swap_append_initial_batch_size)
))
assert(cfg.swap_append_min_batch_size == 5000, string.format(
  "expected swap_append_min_batch_size=5000, got %s",
  tostring(cfg.swap_append_min_batch_size)
))

print("ok")
EOF
