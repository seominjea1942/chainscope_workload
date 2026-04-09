#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local json = require("json")
require("config")
local prepare_state = require("prepare_state")

local function result_with_row(row)
  local fetched = false
  return {
    fetch_row = function()
      if fetched then
        return nil
      end
      fetched = true
      return row
    end,
  }
end

local store = {
  runs = {},
}

local con = {}

function con:query(sql)
  local selected_run_id = sql:match("^SELECT run_id, phase, profile, shard_count, config_json FROM prepare_runs WHERE run_id = '([^']+)' LIMIT 1$")
  if selected_run_id then
    local row = store.runs[selected_run_id]
    if not row then
      return nil
    end
    return result_with_row({
      row.run_id,
      row.phase,
      row.profile,
      tostring(row.shard_count),
      row.config_json,
    })
  end

  local replace_run_id, phase, profile, shard_count, config_json = sql:match(
    "^REPLACE INTO prepare_runs %(run_id, phase, profile, shard_count, config_json%) VALUES %('([^']+)', '([^']+)', '([^']+)', (%d+), '(.*)'%)$"
  )
  if replace_run_id then
    store.runs[replace_run_id] = {
      run_id = replace_run_id,
      phase = phase,
      profile = profile,
      shard_count = tonumber(shard_count),
      config_json = config_json:gsub("''", "'"),
    }
    return result_with_row(nil)
  end

  error("unexpected SQL: " .. sql)
end

local base_cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "guard-run",
  shard_count = 2,
}

prepare_state.ensure_run(con, base_cfg, {
  profile = "validation",
  phase = "shard-prepare",
  shard_count = 2,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
  swap_count = 400,
  history_hours = 6,
  candle_interval_min = 30,
})

local ok, err = pcall(function()
  prepare_state.ensure_run(con, base_cfg, {
    profile = "validation",
    phase = "shard-prepare",
    shard_count = 2,
    token_count = 64,
    pool_count = 96,
    hot_pool_count = 12,
    warm_pool_count = 24,
    swap_count = 800,
    history_hours = 6,
    candle_interval_min = 30,
  })
end)

assert(not ok, "expected prepare_state.ensure_run to reject changed config for same run-id")
assert(string.find(err, "prepare run config mismatch", 1, true), err)
assert(string.find(err, "swap_count", 1, true), err)

local stored = json.decode(store.runs["guard-run"].config_json)
assert(stored.swap_count == 400, "existing prepare_runs row must remain unchanged after rejected replay")

print("ok")
EOF
