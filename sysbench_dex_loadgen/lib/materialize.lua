local auxiliary = require("auxiliary")
local db_snapshot = require("db_snapshot")
local derive = require("derive")
local error_render = require("error_render")
local validator = require("validate")
local vector_tables = require("vector_tables")

local M = {}

local function shallow_copy(tbl)
  local out = {}
  for key, value in pairs(tbl or {}) do
    out[key] = value
  end
  return out
end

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

local function render_runtime_error(err)
  return error_render.render(err, "runtime error")
end

local function runtime_error_handler(err)
  return debug.traceback(render_runtime_error(err), 2)
end

local function is_retryable_materialize_error(err, stage)
  local message = render_runtime_error(err)
  if string.find(message, "2013", 1, true) ~= nil and
      string.find(message, "Lost connection to MySQL server during query", 1, true) ~= nil then
    return true
  end

  if string.find(message, "9004", 1, true) ~= nil and
      string.find(message, "Resolve lock timeout", 1, true) ~= nil then
    return true
  end

  local lower_message = string.lower(message)
  if string.find(message, "1105", 1, true) ~= nil and
      string.find(lower_message, "lock wait timeout", 1, true) ~= nil then
    return true
  end

  if tostring(stage) == "snapshot" and
      (string.find(message, "1105", 1, true) ~= nil or string.find(message, "8175", 1, true) ~= nil) and
      (string.find(lower_message, "memory limit", 1, true) ~= nil or
       string.find(lower_message, "tiflashexception", 1, true) ~= nil or
       string.find(lower_message, "mpp stream", 1, true) ~= nil) then
    return true
  end

  return false
end

local function checkpoint_status_map(con, cfg, deps)
  if deps.prepare_state and deps.prepare_state.load_materialize_checkpoints then
    return deps.prepare_state.load_materialize_checkpoints(con, cfg)
  end
  return {}
end

local function save_checkpoint(con, cfg, deps, stage, status)
  if not deps.prepare_state or not deps.prepare_state.save_materialize_checkpoint then
    return
  end

  local ok, err = pcall(deps.prepare_state.save_materialize_checkpoint, con, cfg, stage, status)
  if ok then
    return
  end

  local rendered = render_runtime_error(err)
  if is_retryable_materialize_error(rendered) then
    io.stderr:write(string.format(
      "WARN: ignored retryable materialize checkpoint failure for run-id=%s stage=%s status=%s: %s\n",
      tostring(cfg.run_id),
      tostring(stage),
      tostring(status),
      rendered
    ))
    return
  end

  error(rendered)
end

local function stage_completed(stage_status, stage)
  return stage_status[stage] ~= nil and stage_status[stage].status == "completed"
end

local function has_materialize_checkpoints(stage_status)
  return next(stage_status or {}) ~= nil
end

local function table_row_count(con, table_name)
  return tonumber(con:query_row(string.format("SELECT COUNT(*) FROM %s", tostring(table_name)))) or 0
end

local function infer_live_substage_completion(con, cfg, stage)
  if stage == "live_wallet_profiles" then
    return table_row_count(con, "wallet_profiles") > 0
  end

  if stage == "live_pool_stats" then
    return table_row_count(con, "pool_stats_live") > 0
  end

  if stage == "live_events" then
    return (tonumber((cfg or {}).event_count) or 0) <= 0 or table_row_count(con, "defi_events") > 0
  end

  return false
end

local function live_substage_completed(con, cfg, stage_status, stage, allow_inference)
  if stage_completed(stage_status, stage) then
    return true
  end

  if not allow_inference then
    return false
  end

  return infer_live_substage_completion(con, cfg, stage)
end

local function set_active_stage(runtime, stage)
  runtime.active_stage = tostring(stage or "initializing")
  return runtime.active_stage
end

local function run_live_tables(con, cfg, deps, derive_mod, runtime, stage_status, allow_inference)
  local active_stage = "live_tables"
  set_active_stage(runtime, active_stage)
  save_checkpoint(con, cfg, deps, active_stage, "running")

  if derive_mod.seed_wallet_profiles and derive_mod.seed_pool_stats and derive_mod.seed_events then
    if not live_substage_completed(con, cfg, stage_status, "live_wallet_profiles", allow_inference) then
      active_stage = "live_wallet_profiles"
      set_active_stage(runtime, active_stage)
      save_checkpoint(con, cfg, deps, active_stage, "running")
      derive_mod.seed_wallet_profiles(con, cfg)
      save_checkpoint(con, cfg, deps, active_stage, "completed")
      stage_status[active_stage] = { status = "completed" }
    end

    if not live_substage_completed(con, cfg, stage_status, "live_pool_stats", allow_inference) then
      active_stage = "live_pool_stats"
      set_active_stage(runtime, active_stage)
      save_checkpoint(con, cfg, deps, active_stage, "running")
      derive_mod.seed_pool_stats(con)
      save_checkpoint(con, cfg, deps, active_stage, "completed")
      stage_status[active_stage] = { status = "completed" }
    end

    if not live_substage_completed(con, cfg, stage_status, "live_events", allow_inference) then
      active_stage = "live_events"
      set_active_stage(runtime, active_stage)
      save_checkpoint(con, cfg, deps, active_stage, "running")
      derive_mod.seed_events(con, cfg)
      save_checkpoint(con, cfg, deps, active_stage, "completed")
      stage_status[active_stage] = { status = "completed" }
    end
  else
    derive_mod.refresh_live_tables(con, cfg)
  end

  active_stage = "live_tables"
  set_active_stage(runtime, active_stage)
  save_checkpoint(con, cfg, deps, active_stage, "completed")
  stage_status[active_stage] = { status = "completed" }
  return active_stage
end

local function collect_counts(con)
  return {
    wallet_profiles = tonumber(con:query_row("SELECT COUNT(*) FROM wallet_profiles")) or 0,
    pool_stats_live = tonumber(con:query_row("SELECT COUNT(*) FROM pool_stats_live")) or 0,
    defi_events = tonumber(con:query_row("SELECT COUNT(*) FROM defi_events")) or 0,
    pattern_shape_embeddings = tonumber(con:query_row("SELECT COUNT(*) FROM pattern_shape_embeddings")) or 0,
    pool_snapshots = tonumber(con:query_row("SELECT COUNT(*) FROM pool_snapshots")) or 0,
    performance_metrics = tonumber(con:query_row("SELECT COUNT(*) FROM performance_metrics")) or 0,
    event_templates = tonumber(con:query_row("SELECT COUNT(*) FROM event_templates")) or 0,
    api_cache = tonumber(con:query_row("SELECT COUNT(*) FROM api_cache")) or 0,
  }
end

function M.run(con, cfg, deps)
  deps = deps or {}

  local derive_mod = deps.derive or derive
  local snapshot_mod = deps.db_snapshot or db_snapshot
  local vector_mod = deps.vector_tables or vector_tables
  local auxiliary_mod = deps.auxiliary or auxiliary
  local validator_mod = deps.validator or validator
  local retry_count = tonumber((cfg or {})._materialize_retry_count) or 0
  local retry_limit = tonumber((cfg or {}).materialize_retry_limit) or 3
  local runtime = { active_stage = "initializing" }
  local stage_status = checkpoint_status_map(con, cfg, deps)
  local allow_live_substage_inference = has_materialize_checkpoints(stage_status)

  local ok, result = xpcall(function()
    if not stage_completed(stage_status, "live_tables") then
      run_live_tables(con, cfg, deps, derive_mod, runtime, stage_status, allow_live_substage_inference)
    end

    local snapshot = nil
    if not stage_completed(stage_status, "vector_tables") or not stage_completed(stage_status, "auxiliary") then
      set_active_stage(runtime, "snapshot")
      snapshot = merge_context(snapshot_mod.capture_materialize(con, cfg), cfg)
    end

    if not stage_completed(stage_status, "vector_tables") then
      set_active_stage(runtime, "vector_tables")
      save_checkpoint(con, cfg, deps, runtime.active_stage, "running")
      vector_mod.seed_dynamic(con, snapshot)
      save_checkpoint(con, cfg, deps, runtime.active_stage, "completed")
      stage_status[runtime.active_stage] = { status = "completed" }
    end

    if not stage_completed(stage_status, "auxiliary") then
      set_active_stage(runtime, "auxiliary")
      save_checkpoint(con, cfg, deps, runtime.active_stage, "running")
      auxiliary_mod.seed(con, snapshot)
      save_checkpoint(con, cfg, deps, runtime.active_stage, "completed")
      stage_status[runtime.active_stage] = { status = "completed" }
    end

    if not stage_completed(stage_status, "validate") then
      set_active_stage(runtime, "validate")
      save_checkpoint(con, cfg, deps, runtime.active_stage, "running")
      validator_mod.run(con)
      save_checkpoint(con, cfg, deps, runtime.active_stage, "completed")
      stage_status[runtime.active_stage] = { status = "completed" }
    end

    return collect_counts(con)
  end, runtime_error_handler)

  if not ok then
    if runtime.active_stage ~= "snapshot" then
      pcall(save_checkpoint, con, cfg, deps, runtime.active_stage, "failed")
    end

    if retry_count < retry_limit and deps.reconnect and is_retryable_materialize_error(result, runtime.active_stage) then
      local retry_cfg = shallow_copy(cfg)
      retry_cfg._materialize_retry_count = retry_count + 1

      io.stderr:write(string.format(
        "WARN: retrying materialize stage for run-id=%s stage=%s attempt=%d/%d after error: %s\n",
        tostring(cfg.run_id),
        tostring(runtime.active_stage),
        retry_cfg._materialize_retry_count,
        retry_limit,
        tostring(result)
      ))

      local reconnect_ok, retry_con = pcall(deps.reconnect, con, retry_cfg, result)
      if reconnect_ok and retry_con then
        return M.run(retry_con, retry_cfg, deps)
      end
    end

    error(render_runtime_error(result))
  end

  return result
end

return M
