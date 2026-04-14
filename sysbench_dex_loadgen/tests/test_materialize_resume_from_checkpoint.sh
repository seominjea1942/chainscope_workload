#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local materialize = require("materialize")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local state = {
  counts = {
    wallet_profiles = 11,
    pool_stats_live = 22,
    defi_events = 33,
    pattern_shape_embeddings = 44,
  },
  checkpoints = {
    live_tables = { status = "completed" },
    vector_tables = { status = "completed" },
  },
}
local calls = {}

local con = {
  query_row = function(_, sql)
    if string.find(sql, "wallet_profiles", 1, true) then
      return tostring(state.counts.wallet_profiles or 0)
    end
    if string.find(sql, "pool_stats_live", 1, true) then
      return tostring(state.counts.pool_stats_live or 0)
    end
    if string.find(sql, "defi_events", 1, true) then
      return tostring(state.counts.defi_events or 0)
    end
    if string.find(sql, "pattern_shape_embeddings", 1, true) then
      return tostring(state.counts.pattern_shape_embeddings or 0)
    end
    if string.find(sql, "pool_snapshots", 1, true) then
      return tostring(state.counts.pool_snapshots or 0)
    end
    if string.find(sql, "performance_metrics", 1, true) then
      return tostring(state.counts.performance_metrics or 0)
    end
    if string.find(sql, "event_templates", 1, true) then
      return tostring(state.counts.event_templates or 0)
    end
    if string.find(sql, "api_cache", 1, true) then
      return tostring(state.counts.api_cache or 0)
    end
    error("unexpected query_row: " .. tostring(sql))
  end,
}

local counts = materialize.run(con, {
  run_id = "materialize-resume",
}, {
  prepare_state = {
    load_materialize_checkpoints = function()
      local copy = {}
      for key, value in pairs(state.checkpoints) do
        copy[key] = { status = value.status }
      end
      return copy
    end,
    save_materialize_checkpoint = function(_, _, stage, status)
      state.checkpoints[stage] = { status = status }
      calls[#calls + 1] = "checkpoint:" .. stage .. ":" .. status
    end,
  },
  derive = {
    refresh_live_tables = function()
      error("live_tables should be skipped")
    end,
  },
  db_snapshot = {
    capture_materialize = function()
      calls[#calls + 1] = "snapshot"
      return { pools = { { address = "pool-a" } } }
    end,
  },
  vector_tables = {
    seed_dynamic = function()
      error("vector_tables should be skipped")
    end,
  },
  auxiliary = {
    seed = function()
      calls[#calls + 1] = "auxiliary"
      state.counts.pool_snapshots = 55
      state.counts.performance_metrics = 6
      state.counts.event_templates = 4
      state.counts.api_cache = 3
      return {
        pool_snapshots = 55,
        performance_metrics = 6,
        event_templates = 4,
        api_cache = 3,
      }
    end,
  },
  validator = {
    run = function()
      calls[#calls + 1] = "validate"
    end,
  },
})

assert_same("snapshot", calls[1], "call1")
assert_same("checkpoint:auxiliary:running", calls[2], "call2")
assert_same("auxiliary", calls[3], "call3")
assert_same("checkpoint:auxiliary:completed", calls[4], "call4")
assert_same("checkpoint:validate:running", calls[5], "call5")
assert_same("validate", calls[6], "call6")
assert_same("checkpoint:validate:completed", calls[7], "call7")
assert_same(55, counts.pool_snapshots, "pool_snapshots")
assert_same(6, counts.performance_metrics, "performance_metrics")
assert_same(4, counts.event_templates, "event_templates")
assert_same(3, counts.api_cache, "api_cache")

print("ok")
EOF
