#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local queries = {}
local prefix_attempts = {}
local con = {
  query = function(_, sql)
    queries[#queries + 1] = sql
    if string.find(sql, "REPLACE INTO prepare_wallet_profile_stage", 1, true) then
      local prefix = sql:match("LIKE '([^']+)%%'")
      prefix_attempts[#prefix_attempts + 1] = prefix
    end
    return { nrows = 0, fetch_row = function() return nil end }
  end,
  query_row = function(_, sql)
    queries[#queries + 1] = sql
    if string.find(sql, "FROM prepare_wallet_profile_bucket_checkpoints", 1, true) then
      return "0"
    end
    if sql == "SELECT COUNT(*) FROM prepare_wallet_profile_stage" then
      return "0"
    end
    if sql == "SELECT COUNT(*) FROM wallet_profiles" then
      return "7"
    end
    error("unexpected query_row: " .. tostring(sql))
  end,
}

local count = derive.seed_wallet_profiles(con, { wallet_count = 500 })
assert(count == "7" or count == 7, "unexpected count")

assert(prefix_attempts[1] == "11", "expected fixed two-char bucket first")
assert(prefix_attempts[2] == "12", "expected fixed two-char bucket second")
assert(prefix_attempts[58] == "1z", "expected first 58 buckets to stay within 1x range")
assert(prefix_attempts[59] == "21", "expected second first-char range after 1z")

print("ok")
EOF
