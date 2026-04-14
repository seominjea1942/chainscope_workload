#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local materialize = require("materialize")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local state = {
  counts = {},
  failed_once = false,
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
  run_id = "materialize-checkpoint-ignore",
}, {
  prepare_state = {
    load_materialize_checkpoints = function()
      return {}
    end,
    save_materialize_checkpoint = function(_, _, stage, status)
      calls[#calls + 1] = "checkpoint:" .. stage .. ":" .. status
      if not state.failed_once and stage == "live_tables" and status == "completed" then
        state.failed_once = true
        error("SQL error, errno = 2013, state = 'HY000': Lost connection to MySQL server during query")
      end
    end,
  },
  derive = {
    refresh_live_tables = function()
      calls[#calls + 1] = "live_tables"
      state.counts.wallet_profiles = 11
      state.counts.pool_stats_live = 22
      state.counts.defi_events = 33
      return 11, 22, 33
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
      calls[#calls + 1] = "vector"
      state.counts.pattern_shape_embeddings = 44
      return { pattern_shape_embeddings = 44 }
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

assert_same(11, counts.wallet_profiles, "wallet_profiles")
assert_same(44, counts.pattern_shape_embeddings, "pattern_shape_embeddings")
assert_same(55, counts.pool_snapshots, "pool_snapshots")
assert_same("checkpoint:live_tables:running", calls[1], "call1")
assert_same("live_tables", calls[2], "call2")
assert_same("checkpoint:live_tables:completed", calls[3], "call3")
assert_same("snapshot", calls[4], "call4")
assert_same("checkpoint:vector_tables:running", calls[5], "call5")
assert_same("vector", calls[6], "call6")

print("ok")
EOF
