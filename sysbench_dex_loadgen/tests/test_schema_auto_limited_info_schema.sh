#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
local root = "sysbench_dex_loadgen/"
package.path = table.concat({
  root .. "?.lua",
  root .. "lib/?.lua",
  package.path,
}, ";")

local schema = require("schema")

local fake = {
  query_row_calls = {},
  queries = {},
}

function fake:query_row(sql)
  self.query_row_calls[#self.query_row_calls + 1] = sql
  if sql == "SELECT VERSION()" then
    return "TiDB-v8.4.0"
  end
  error("unexpected query_row: " .. tostring(sql))
end

function fake:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

schema.create_all(fake, root, {schema_mode = "auto"})

assert(#fake.queries > 0, "expected schema statements to execute")
for _, sql in ipairs(fake.query_row_calls) do
  assert(not sql:find("CLUSTER_INFO", 1, true), "auto schema detection must not query CLUSTER_INFO")
end

local joined = table.concat(fake.queries, "\n")
assert(joined:find("`embedding` vector(", 1, true), "expected live schema for supported TiDB version")

print("ok")
EOF
