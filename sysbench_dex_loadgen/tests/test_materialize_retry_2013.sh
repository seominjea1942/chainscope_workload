#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local materialize = require("materialize")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local function make_con(name, state)
  return {
    name = name,
    disconnect = function() end,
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
end

local state = {
  counts = {},
  checkpoints = {},
}
local calls = {}
local vector_attempts = 0
local reconnect_calls = 0

local counts = materialize.run(make_con("initial", state), {
  run_id = "materialize-retry-2013",
  materialize_retry_limit = 3,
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
  reconnect = function(con, retry_cfg, err)
    reconnect_calls = reconnect_calls + 1
    calls[#calls + 1] = "reconnect:" .. tostring(con.name)
    assert_same(1, retry_cfg._materialize_retry_count, "retry count")
    assert(string.find(err, "2013", 1, true), err)
    return make_con("retry-" .. reconnect_calls, state)
  end,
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
      vector_attempts = vector_attempts + 1
      calls[#calls + 1] = "vector:" .. vector_attempts
      if vector_attempts == 1 then
        error("SQL error, errno = 2013, state = 'HY000': Lost connection to MySQL server during query")
      end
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

assert_same(1, reconnect_calls, "reconnect_calls")
assert_same(2, vector_attempts, "vector_attempts")
assert_same("completed", state.checkpoints.live_tables.status, "live_tables checkpoint")
assert_same("completed", state.checkpoints.vector_tables.status, "vector_tables checkpoint")
assert_same("completed", state.checkpoints.auxiliary.status, "auxiliary checkpoint")
assert_same("completed", state.checkpoints.validate.status, "validate checkpoint")
assert_same(11, counts.wallet_profiles, "wallet_profiles")
assert_same(22, counts.pool_stats_live, "pool_stats_live")
assert_same(33, counts.defi_events, "defi_events")
assert_same(44, counts.pattern_shape_embeddings, "pattern_shape_embeddings")
assert_same(55, counts.pool_snapshots, "pool_snapshots")

assert_same("checkpoint:live_tables:running", calls[1], "call1")
assert_same("live_tables", calls[2], "call2")
assert_same("checkpoint:live_tables:completed", calls[3], "call3")
assert_same("snapshot", calls[4], "call4")
assert_same("checkpoint:vector_tables:running", calls[5], "call5")
assert_same("vector:1", calls[6], "call6")
assert_same("checkpoint:vector_tables:failed", calls[7], "call7")
assert_same("reconnect:initial", calls[8], "call8")
assert_same("snapshot", calls[9], "call9")
assert_same("checkpoint:vector_tables:running", calls[10], "call10")
assert_same("vector:2", calls[11], "call11")
assert_same("checkpoint:vector_tables:completed", calls[12], "call12")
assert_same("checkpoint:auxiliary:running", calls[13], "call13")
assert_same("auxiliary", calls[14], "call14")
assert_same("checkpoint:auxiliary:completed", calls[15], "call15")
assert_same("checkpoint:validate:running", calls[16], "call16")
assert_same("validate", calls[17], "call17")
assert_same("checkpoint:validate:completed", calls[18], "call18")

print("ok")
EOF
