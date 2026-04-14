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
    wallet_profiles = 258518,
    pool_stats_live = 0,
    defi_events = 0,
    pattern_shape_embeddings = 44,
    pool_snapshots = 55,
    performance_metrics = 6,
    event_templates = 4,
    api_cache = 3,
  },
  checkpoints = {
    live_tables = { status = "running" },
    vector_tables = { status = "completed" },
    auxiliary = { status = "completed" },
    validate = { status = "completed" },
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
  run_id = "materialize-live-substage-resume",
  event_count = 10,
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
    seed_wallet_profiles = function()
      error("wallet_profiles should be inferred complete and skipped")
    end,
    seed_pool_stats = function()
      calls[#calls + 1] = "pool_stats"
      state.counts.pool_stats_live = 129731
      return state.counts.pool_stats_live
    end,
    seed_events = function()
      calls[#calls + 1] = "events"
      state.counts.defi_events = 981337
      return state.counts.defi_events
    end,
  },
})

assert_same("checkpoint:live_tables:running", calls[1], "call1")
assert_same("checkpoint:live_pool_stats:running", calls[2], "call2")
assert_same("pool_stats", calls[3], "call3")
assert_same("checkpoint:live_pool_stats:completed", calls[4], "call4")
assert_same("checkpoint:live_events:running", calls[5], "call5")
assert_same("events", calls[6], "call6")
assert_same("checkpoint:live_events:completed", calls[7], "call7")
assert_same("checkpoint:live_tables:completed", calls[8], "call8")
assert_same(258518, counts.wallet_profiles, "wallet_profiles")
assert_same(129731, counts.pool_stats_live, "pool_stats_live")
assert_same(981337, counts.defi_events, "defi_events")

print("ok")
EOF
