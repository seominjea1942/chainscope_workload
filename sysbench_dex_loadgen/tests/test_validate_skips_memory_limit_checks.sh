#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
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

local warns = {}
local original_stderr = io.stderr
io.stderr = {
  write = function(_, ...)
    local parts = {}
    for index = 1, select("#", ...) do
      parts[#parts + 1] = tostring(select(index, ...))
    end
    warns[#warns + 1] = table.concat(parts, "")
  end,
}

local con = {
  query_row = function(_, sql)
    if string.find(sql, "LEFT JOIN swap_transactions st ON st.trader_wallet = wp.address", 1, true) then
      error("SQL error, errno = 8175, state = 'HY000': Your query has been cancelled due to exceeding the allowed memory limit for a single SQL query")
    end
    return "0"
  end,
}

local ok, results = pcall(validate.run, con)
print = original_print
io.stderr = original_stderr

assert(ok, tostring(results))

local saw_skipped = false
for _, line in ipairs(lines) do
  if string.find(line, "wallet_profiles:", 1, true) and string.find(line, "inactive_wallets=skipped", 1, true) then
    saw_skipped = true
    break
  end
end
assert(saw_skipped, "expected inactive_wallets=skipped in validation output")

local saw_warn = false
for _, line in ipairs(warns) do
  if string.find(line, "skipped retryable validation query", 1, true) then
    saw_warn = true
    break
  end
end
assert(saw_warn, "expected retryable validation warning")

assert(type(results) == "table" and #results > 0, "expected validation results")

print("ok")
EOF
