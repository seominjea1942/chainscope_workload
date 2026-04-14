#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local queries = {}
local prefix_attempts = {}
local checkpoint_rows = {
  {"11", "completed"},
}

local function checkpoint_result()
  local index = 0
  return {
    fetch_row = function()
      index = index + 1
      return checkpoint_rows[index]
    end,
  }
end

local con = {
  query = function(_, sql)
    queries[#queries + 1] = sql
    if string.find(sql, "FROM prepare_wallet_profile_bucket_checkpoints", 1, true) then
      return checkpoint_result()
    end
    if string.find(sql, "REPLACE INTO prepare_wallet_profile_stage", 1, true) then
      local prefix = sql:match("LIKE '([^']+)%%'")
      prefix_attempts[#prefix_attempts + 1] = prefix
      if prefix == "11" then
        error("completed prefix 11 should have been skipped")
      end
    end
    return { nrows = 0, fetch_row = function() return nil end }
  end,
  query_row = function(_, sql)
    queries[#queries + 1] = sql
    if string.find(sql, "FROM prepare_wallet_profile_bucket_checkpoints", 1, true) then
      return "1"
    end
    if sql == "SELECT COUNT(*) FROM prepare_wallet_profile_stage" then
      return "5"
    end
    if sql == "SELECT COUNT(*) FROM wallet_profiles" then
      return "9"
    end
    error("unexpected query_row: " .. tostring(sql))
  end,
}

local count = derive.seed_wallet_profiles(con, {
  run_id = "wallet-profile-resume",
  wallet_count = 500,
})
assert(count == "9" or count == 9, "unexpected count")
assert(prefix_attempts[1] == "12", string.format("expected first resumed prefix 12, got %s", tostring(prefix_attempts[1])))

local saw_stage_clear = false
for _, sql in ipairs(queries) do
  if sql == "DELETE FROM prepare_wallet_profile_stage" then
    saw_stage_clear = true
    break
  end
end
assert(not saw_stage_clear, "resume path must not clear stage table")

print("ok")
EOF
