#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local prepare_state = require("prepare_state")

local count_queries = 0
local select_queries = 0
local con = {
  query_row = function(_, sql)
    if string.find(sql, "SELECT COUNT%(%*%) FROM prepare_materialize_checkpoints", 1) then
      count_queries = count_queries + 1
      return "0"
    end
    error("unexpected query_row: " .. tostring(sql))
  end,
  query = function(_, sql)
    if string.find(sql, "SELECT stage, status, updated_at FROM prepare_materialize_checkpoints", 1, true) then
      select_queries = select_queries + 1
      return {
        fetch_row = function()
          error("fetch_row should not be called when checkpoint count is zero")
        end,
      }
    end
    error("unexpected query: " .. tostring(sql))
  end,
}

local checkpoints = prepare_state.load_materialize_checkpoints(con, {
  run_id = "empty-materialize-checkpoints",
})

assert(next(checkpoints) == nil, "expected no checkpoints")
assert(count_queries == 1, string.format("expected one count query, got %d", count_queries))
assert(select_queries == 0, string.format("expected no select query, got %d", select_queries))

print("ok")
EOF
