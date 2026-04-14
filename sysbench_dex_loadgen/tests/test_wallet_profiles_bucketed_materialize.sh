#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local queries = {}
local con = {
  query = function(_, sql)
    queries[#queries + 1] = sql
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
      return "123"
    end
    error("unexpected query_row: " .. tostring(sql))
  end,
}

local count = derive.seed_wallet_profiles(con, { wallet_count = 500 })
assert(count == "123" or count == 123, "unexpected count")

local saw_stage_create = false
local saw_stage_clear = false
local saw_checkpoint_create = false
local stage_inserts = 0
local saw_final_insert = false
local first_prefix = nil

for _, sql in ipairs(queries) do
  if string.find(sql, "CREATE TABLE IF NOT EXISTS prepare_wallet_profile_stage", 1, true) then
    saw_stage_create = true
  end
  if string.find(sql, "CREATE TABLE IF NOT EXISTS prepare_wallet_profile_bucket_checkpoints", 1, true) then
    saw_checkpoint_create = true
  end
  if sql == "DELETE FROM prepare_wallet_profile_stage" then
    saw_stage_clear = true
  end
  if string.find(sql, "REPLACE INTO prepare_wallet_profile_stage", 1, true) then
    stage_inserts = stage_inserts + 1
    local prefix = sql:match("LIKE '([^']+)%%'")
    if first_prefix == nil then
      first_prefix = prefix
    end
    assert(string.find(sql, "USE INDEX (idx_trader)", 1, true), "bucketed stage query must use idx_trader")
    assert(string.find(sql, "GROUP BY st.trader_wallet", 1, true), "bucketed stage query must group by trader_wallet")
    assert(prefix ~= nil and #prefix == 2, "wallet profile buckets must use two-character prefixes")
  end
  if string.find(sql, "REPLACE INTO wallet_profiles", 1, true) and
      string.find(sql, "FROM prepare_wallet_profile_stage", 1, true) then
    saw_final_insert = true
  end
end

assert(saw_stage_create, "expected stage table create")
assert(saw_checkpoint_create, "expected checkpoint table create")
assert(saw_stage_clear, "expected stage table clear")
assert(first_prefix == "11", string.format("expected first bucket prefix 11, got %s", tostring(first_prefix)))
assert(stage_inserts >= 1000, string.format("expected many stage inserts, got %d", stage_inserts))
assert(saw_final_insert, "expected final insert from stage table")

print("ok")
EOF
