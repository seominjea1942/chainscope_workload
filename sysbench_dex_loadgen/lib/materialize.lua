local auxiliary = require("auxiliary")
local db_snapshot = require("db_snapshot")
local derive = require("derive")
local validator = require("validate")
local vector_tables = require("vector_tables")

local M = {}

local function merge_context(snapshot, cfg)
  local ctx = {}

  for key, value in pairs(cfg or {}) do
    ctx[key] = value
  end

  for key, value in pairs(snapshot or {}) do
    ctx[key] = value
  end

  return ctx
end

function M.run(con, cfg)
  local wallet_profiles, pool_stats_live, defi_events = derive.refresh_live_tables(con, cfg)
  local snapshot = merge_context(db_snapshot.capture(con), cfg)
  local vector_counts = vector_tables.seed_dynamic(con, snapshot)
  local auxiliary_counts = auxiliary.seed(con, snapshot)

  validator.run(con)

  return {
    wallet_profiles = tonumber(wallet_profiles) or 0,
    pool_stats_live = tonumber(pool_stats_live) or 0,
    defi_events = tonumber(defi_events) or 0,
    pattern_shape_embeddings = tonumber((vector_counts or {}).pattern_shape_embeddings) or 0,
    pool_snapshots = tonumber((auxiliary_counts or {}).pool_snapshots) or 0,
    performance_metrics = tonumber((auxiliary_counts or {}).performance_metrics) or 0,
    event_templates = tonumber((auxiliary_counts or {}).event_templates) or 0,
    api_cache = tonumber((auxiliary_counts or {}).api_cache) or 0,
  }
end

return M
