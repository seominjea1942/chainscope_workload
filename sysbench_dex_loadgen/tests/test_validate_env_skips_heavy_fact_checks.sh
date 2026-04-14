#!/usr/bin/env bash
set -euo pipefail

VALIDATE_SKIP_HEAVY_FACT_CHECKS=1 lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local validate = require("validate")

local lines = {}
local original_print = print
print = function(...)
  local parts = {}
  for index = 1, select("#", ...) do
    parts[#parts + 1] = tostring(select(index, ...))
  end
  lines[#lines + 1] = table.concat(parts, " ")
end

local con = {
  query_row = function(_, sql)
    if sql == "SELECT COUNT(*) FROM price_history" then
      error("heavy fact-table count should have been skipped")
    end
    if string.find(sql, "FROM swap_transactions", 1, true) then
      error("heavy swap query should have been skipped")
    end
    if string.find(sql, "LEFT JOIN swap_transactions", 1, true) then
      error("heavy wallet_profiles join should have been skipped")
    end
    return "0"
  end,
}

local ok, results = pcall(validate.run, con)
print = original_print

assert(ok, tostring(results))

local saw_price_history_skip = false
local saw_swap_skip = false
for _, line in ipairs(lines) do
  if string.find(line, "price_history:", 1, true) and string.find(line, "rows=skipped", 1, true) then
    saw_price_history_skip = true
  end
  if string.find(line, "swap_transactions:", 1, true) and string.find(line, "rows=skipped", 1, true) then
    saw_swap_skip = true
  end
end

assert(saw_price_history_skip, "expected price_history skip output")
assert(saw_swap_skip, "expected swap_transactions skip output")
assert(type(results) == "table" and #results > 0, "expected validation results")

print("ok")
EOF
