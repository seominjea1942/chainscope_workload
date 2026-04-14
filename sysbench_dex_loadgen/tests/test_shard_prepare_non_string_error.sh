#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "non-string-error-run",
  shard_count = 4,
  shard_id = 3,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
}

local statuses = {}
local ok, err = pcall(function()
  shard_prepare.run({ name = "initial" }, cfg, {
    prepare_state = {
      ensure_run = function()
        return nil
      end,
      mark_shard = function(_, _, status)
        statuses[#statuses + 1] = status
      end,
    },
    history = {
      load_pools_for_prepare = function()
        return {
          { address = "pool-a" },
        }
      end,
      seed_price_history = function()
        return 0
      end,
      seed_swaps = function()
        error({ code = "boom" })
      end,
    },
  })
end)

assert(ok == false, "run should fail")
assert(type(err) == "string", "error should be rendered to string")
assert(string.find(err, "non-string runtime error", 1, true), err)
assert(string.find(err, "table", 1, true), err)
assert(statuses[1] == "running", "should mark shard running before failure")
assert(statuses[2] == "failed", "should mark shard failed on fatal error")

print("ok")
EOF
