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

return M
