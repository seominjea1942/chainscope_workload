#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local prepare_state = require("prepare_state")

local function result_with_rows(rows)
  local idx = 0
  return {
    fetch_row = function()
      idx = idx + 1
      return rows[idx]
    end,
  }
end

local store = {
  runs = {
    ["append-ready-run"] = {
      run_id = "append-ready-run",
      phase = "shard-prepare",
      profile = "validation",
      shard_count = 4,
      config_json = '{"run_id":"append-ready-run","profile":"validation","shard_count":4,"swap_count":10,"resume_from":"swaps"}',
    },
  },
  shard_progress = {
    [0] = "completed",
    [1] = "failed",
    [2] = "completed",
    [3] = "failed",
  },
}

local con = {}

function con:query_row(sql)
  local counted_run = sql:match("^SELECT COUNT%(%*%) FROM prepare_runs WHERE run_id = '([^']+)'$")
  if counted_run then
    return store.runs[counted_run] and "1" or "0"
  end

  local progress_run = sql:match(
    "^SELECT COUNT%(%*%) FROM prepare_shard_progress WHERE run_id = '([^']+)' AND phase = 'shard%-prepare' AND status = 'completed'$"
  )
  if progress_run then
    local completed = 0
    for _, status in pairs(store.shard_progress) do
      if status == "completed" then
        completed = completed + 1
      end
    end
    return tostring(completed)
  end

  local lease_run = sql:match("^SELECT COUNT%(%*%) FROM prepare_append_shard_leases WHERE run_id = '([^']+)'$")
  if lease_run then
    return "0"
  end

  local outstanding_run = sql:match(
    "^SELECT COUNT%(%*%) FROM prepare_append_swap_batches WHERE run_id = '([^']+)' AND status <> 'committed'$"
  )
  if outstanding_run then
    return "0"
  end

  error("unexpected query_row: " .. tostring(sql))
end

function con:query(sql)
  local selected_run_id = sql:match("^SELECT run_id, phase, profile, shard_count, config_json FROM prepare_runs WHERE run_id = '([^']+)' LIMIT 1$")
  if selected_run_id then
    local row = store.runs[selected_run_id]
    if not row then
      return nil
    end
    return result_with_rows({
      {
        row.run_id,
        row.phase,
        row.profile,
        tostring(row.shard_count),
        row.config_json,
      },
    })
  end

  local append_run = sql:match(
    "^SELECT shard_id, COALESCE%(SUM%(batch_end_seq %- batch_start_seq %+ 1%), 0%) FROM prepare_append_swap_batches WHERE run_id = '([^']+)' AND status = 'committed' GROUP BY shard_id$"
  )
  if append_run then
    return result_with_rows({
      {"0", "3"},
      {"1", "3"},
      {"2", "2"},
      {"3", "2"},
    })
  end

  local replace_run_id, shard_id, phase, status = sql:match(
    "^REPLACE INTO prepare_shard_progress %(run_id, shard_id, phase, status%) VALUES %('([^']+)', (%d+), '([^']+)', '([^']+)'%)$"
  )
  if replace_run_id then
    assert(replace_run_id == "append-ready-run", "unexpected replace run-id")
    assert(phase == "shard-prepare", "unexpected phase")
    store.shard_progress[tonumber(shard_id)] = status
    return result_with_rows({})
  end

  error("unexpected query: " .. tostring(sql))
end

local run = prepare_state.ensure_materialize_ready(con, {
  run_id = "append-ready-run",
})

assert(run.run_id == "append-ready-run", "expected returned run")
for shard_id = 0, 3 do
  assert(store.shard_progress[shard_id] == "completed", string.format("shard %d should reconcile to completed", shard_id))
end

print("ok")
EOF
