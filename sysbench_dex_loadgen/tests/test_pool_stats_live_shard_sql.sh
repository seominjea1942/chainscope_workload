#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local sql_calls = {}
local query_row_calls = {}
local con = {}

function con:query(sql)
  sql_calls[#sql_calls + 1] = sql
  return true
end

function con:query_row(sql)
  query_row_calls[#query_row_calls + 1] = sql
  return 21
end

local rows = derive.upsert_live_pool_stats_shard(con, 2, 6)

assert(rows == 21, string.format("expected shard row count, got %s", tostring(rows)))
assert(#sql_calls == 1, string.format("expected one sql call, got %d", #sql_calls))
assert(string.find(sql_calls[1], "REPLACE INTO pool_stats_live", 1, true), sql_calls[1])
assert(string.find(sql_calls[1], "MOD(CRC32(p.address), 6) = 2", 1, true), sql_calls[1])
assert(string.find(sql_calls[1], "MOD(CRC32(st.pool_address), 6) = 2", 1, true), sql_calls[1])
assert(#query_row_calls == 1, string.format("expected one count query, got %d", #query_row_calls))
assert(string.find(query_row_calls[1], "MOD(CRC32(address), 6) = 2", 1, true), query_row_calls[1])

print("ok")
EOF
