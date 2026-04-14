#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local sql_calls = {}
local con = {}
function con:query(sql)
  sql_calls[#sql_calls + 1] = sql
  return true
end

local pruned = derive.prune_swap_retention(con, {
  live_swap_retention_delete_batch_size = 50000,
}, 856866301)

assert(pruned == 50000, string.format("expected capped prune size, got %s", tostring(pruned)))
assert(#sql_calls == 1, string.format("expected one sql call, got %d", #sql_calls))
assert(string.find(sql_calls[1], "DELETE FROM swap_transactions", 1, true), sql_calls[1])
assert(string.find(sql_calls[1], "ORDER BY timestamp ASC, generation_key ASC", 1, true), sql_calls[1])
assert(string.find(sql_calls[1], "LIMIT 50000", 1, true), sql_calls[1])
assert(not string.find(sql_calls[1], "JOIN (", 1, true), sql_calls[1])

print("ok")
EOF
