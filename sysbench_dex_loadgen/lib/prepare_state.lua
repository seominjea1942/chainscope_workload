local json = require("json")
local sql_util = require("sql_util")

local M = {}

local sql_quote = sql_util.quote

local function sql_integer(value)
  return string.format("%.0f", tonumber(value) or 0)
end
local immutable_run_keys = {
  "profile",
  "shard_count",
  "token_count",
  "pool_count",
  "hot_pool_count",
  "warm_pool_count",
  "swap_count",
  "wallet_count",
  "event_count",
  "history_hours",
  "candle_interval_min",
  "seed",
}

local function run_id(cfg)
  if cfg.run_id and cfg.run_id ~= "" then
    return cfg.run_id
  end
  return string.format("%s-%s", cfg.profile or "run", cfg.phase or "bootstrap")
end

local function each_result_row(result, callback)
  if not result then
    return
  end

  if result.nrows ~= nil then
    for _ = 1, tonumber(result.nrows) or 0 do
      local row = result:fetch_row()
      if not row then
        break
      end
      callback(row)
    end
    return
  end

  while true do
    local row = result:fetch_row()
    if not row then
      break
    end
    callback(row)
  end
end

local function query_single_row(con, sql)
  local result = con:query(sql)
  if not result then
    return nil
  end

  if result.nrows ~= nil and (tonumber(result.nrows) or 0) <= 0 then
    return nil
  end

  return result:fetch_row()
end

local function row_count(con, sql)
  return tonumber(con:query_row(sql)) or 0
end

local function build_run_config(cfg, manifest)
  local payload = {
    run_id = run_id(cfg),
    profile = cfg.profile or "tiny",
    shard_count = tonumber(cfg.shard_count) or 1,
    token_count = tonumber(cfg.token_count) or 0,
    pool_count = tonumber(cfg.pool_count) or 0,
    hot_pool_count = tonumber(cfg.hot_pool_count) or 0,
    warm_pool_count = tonumber(cfg.warm_pool_count) or 0,
    swap_count = tonumber(cfg.swap_count) or 0,
    wallet_count = tonumber(cfg.wallet_count) or 0,
    event_count = tonumber(cfg.event_count) or 0,
    history_hours = tonumber(cfg.history_hours) or 0,
    candle_interval_min = tonumber(cfg.candle_interval_min) or 0,
    seed = tonumber(cfg.seed) or 0,
    resume_from = tostring(cfg.resume_from or ""),
  }

  for key, value in pairs(manifest or {}) do
    payload[key] = value
  end

  return payload
end

local function assert_run_config_compatible(existing, payload)
  local differing = {}
  local existing_config = existing and existing.config or {}

  for _, key in ipairs(immutable_run_keys) do
    local existing_value = existing_config[key]
    local current_value = payload[key]
    if existing_value ~= nil and current_value ~= nil and existing_value ~= current_value then
      differing[#differing + 1] = key
    end
  end

  assert(
    #differing == 0,
    string.format(
      "prepare run config mismatch for run-id=%s: %s",
      tostring(existing.run_id),
      table.concat(differing, ", ")
    )
  )
end

function M.ensure_run(con, cfg, manifest)
  local payload = build_run_config(cfg, manifest)
  local existing = M.load_run(con, cfg)
  if existing then
    assert_run_config_compatible(existing, payload)
  end

  con:query(string.format(
    "REPLACE INTO prepare_runs (run_id, phase, profile, shard_count, config_json) VALUES (%s, %s, %s, %d, %s)",
    sql_quote(run_id(cfg)),
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(cfg.profile or "tiny"),
    tonumber(cfg.shard_count) or 1,
    sql_quote(json.encode(payload))
  ))
end

function M.mark_shard(con, cfg, status)
  con:query(string.format(
    "REPLACE INTO prepare_shard_progress (run_id, shard_id, phase, status) VALUES (%s, %d, %s, %s)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(status or "pending")
  ))
end

function M.load_shard_checkpoint(con, cfg, stage)
  local checkpoint_where = string.format(
    "run_id = %s AND shard_id = %d AND phase = %s AND stage = %s",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(stage or "swaps")
  )
  if row_count(con, "SELECT COUNT(*) FROM prepare_shard_checkpoints WHERE " .. checkpoint_where) == 0 then
    return nil
  end

  local row = query_single_row(con, string.format(
    "SELECT stage, next_swap_index, rng_state FROM prepare_shard_checkpoints " ..
      "WHERE %s LIMIT 1",
    checkpoint_where
  ))
  if not row then
    return nil
  end

  return {
    stage = row[1],
    next_swap_index = tonumber(row[2]) or 1,
    rng_state = tonumber(row[3]) or 0,
  }
end

function M.save_shard_checkpoint(con, cfg, stage, next_swap_index, rng_state)
  con:query(string.format(
    "REPLACE INTO prepare_shard_checkpoints " ..
      "(run_id, shard_id, phase, stage, next_swap_index, rng_state) VALUES (%s, %d, %s, %s, %s, %s)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(stage or "swaps"),
    sql_integer(next_swap_index),
    sql_integer(rng_state)
  ))
end

function M.load_materialize_checkpoints(con, cfg)
  local checkpoints = {}
  local checkpoint_where = string.format("run_id = %s", sql_quote(run_id(cfg)))
  if row_count(con, "SELECT COUNT(*) FROM prepare_materialize_checkpoints WHERE " .. checkpoint_where) == 0 then
    return checkpoints
  end

  local result = con:query(string.format(
    "SELECT stage, status, updated_at FROM prepare_materialize_checkpoints WHERE %s",
    checkpoint_where
  ))
  if not result then
    return checkpoints
  end

  each_result_row(result, function(row)
    local stage = tostring(row[1] or "")
    if stage ~= "" then
      checkpoints[stage] = {
        stage = stage,
        status = tostring(row[2] or ""),
        updated_at = row[3],
      }
    end
  end)

  return checkpoints
end

function M.save_materialize_checkpoint(con, cfg, stage, status)
  con:query(string.format(
    "REPLACE INTO prepare_materialize_checkpoints (run_id, stage, status) VALUES (%s, %s, %s)",
    sql_quote(run_id(cfg)),
    sql_quote(stage or ""),
    sql_quote(status or "running")
  ))
end

function M.load_run(con, cfg)
  local run_where = string.format("run_id = %s", sql_quote(run_id(cfg)))
  if row_count(con, "SELECT COUNT(*) FROM prepare_runs WHERE " .. run_where) == 0 then
    return nil
  end

  local row = query_single_row(con, string.format(
    "SELECT run_id, phase, profile, shard_count, config_json FROM prepare_runs WHERE %s LIMIT 1",
    run_where
  ))
  if not row then
    return nil
  end

  local decoded = {}
  if row[5] and row[5] ~= "" then
    decoded = json.decode(row[5])
  end

  return {
    run_id = row[1],
    phase = row[2],
    profile = row[3],
    shard_count = tonumber(row[4]) or 0,
    config = decoded,
  }
end

function M.ensure_materialize_ready(con, cfg)
  local existing = M.load_run(con, cfg)
  assert(existing, string.format("prepare run not found for run-id=%s; run shard-prepare first", tostring(cfg.run_id)))

  local expected = math.max(1, tonumber(existing.shard_count) or 0)
  local completed = tonumber(con:query_row(string.format(
    "SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = %s AND phase = 'shard-prepare' AND status = 'completed'",
    sql_quote(existing.run_id)
  ))) or 0

  assert(
    completed == expected,
    string.format(
      "materialize requires all shard-prepare shards to complete for run-id=%s (completed %d/%d)",
      existing.run_id,
      completed,
      expected
    )
  )

  return existing
end

return M
