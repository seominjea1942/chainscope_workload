local json = require("json")
local sql_util = require("sql_util")

local M = {}

local sql_quote = sql_util.quote

local function run_id(cfg)
  if cfg.run_id and cfg.run_id ~= "" then
    return cfg.run_id
  end
  return string.format("%s-%s", cfg.profile or "run", cfg.phase or "bootstrap")
end

local function query_single_row(con, sql)
  local result = con:query(sql)
  if not result then
    return nil
  end

  return result:fetch_row()
end

function M.ensure_run(con, cfg, manifest)
  local payload = manifest or {
    profile = cfg.profile,
    phase = cfg.phase,
    shard_count = cfg.shard_count,
    token_count = cfg.token_count,
    pool_count = cfg.pool_count,
  }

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

function M.load_run(con, cfg)
  local row = query_single_row(con, string.format(
    "SELECT run_id, phase, profile, shard_count FROM prepare_runs WHERE run_id = %s LIMIT 1",
    sql_quote(run_id(cfg))
  ))
  if not row then
    return nil
  end

  return {
    run_id = row[1],
    phase = row[2],
    profile = row[3],
    shard_count = tonumber(row[4]) or 0,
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
