#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local derive = require("derive")

local function make_result(rows)
  return {
    nrows = #rows,
    _rows = rows,
    _index = 0,
    fetch_row = function(self)
      self._index = self._index + 1
      return self._rows[self._index]
    end,
  }
end

local fake_con = {insert_sqls = {}}
function fake_con:query(sql)
  if sql:find("FROM swap_transactions", 1, true) then
    return make_result({
      {"1000000000000", "pool_1", "Meteora", "wallet_whale", "159000", "buy", "whale", "JTO", "USDC", "5000", "3.5"},
      {"1000000001000", "pool_1", "Meteora", "wallet_smart", "12000", "buy", "smart_money", "JTO", "USDC", "5000", "3.5"},
      {"1000000002000", "pool_1", "Meteora", "wallet_small", "800", "sell", "retail", "JTO", "USDC", "5000", "3.5"},
    })
  end

  if sql:find("FROM pools", 1, true) then
    return make_result({
      {"pool_1", "Meteora", "JTO", "USDC", "5000", "10000"},
    })
  end

  if sql:find("INSERT INTO defi_events", 1, true) then
    self.insert_sqls[#self.insert_sqls + 1] = sql
    return true
  end

  return true
end

local inserted = derive.append_live_events(fake_con, {pool_count = 1}, nil, 3)
local captured_sql = table.concat(fake_con.insert_sqls, "\n")

assert(inserted == 3, string.format("expected three events, got %s", tostring(inserted)))
assert(captured_sql:find("whale bought", 1, true), captured_sql)
assert(captured_sql:find("smart money bought", 1, true), captured_sql)
assert(captured_sql:find("JTO", 1, true), captured_sql)
assert(captured_sql:find("via Meteora", 1, true), captured_sql)
assert(captured_sql:find("$159K", 1, true), captured_sql)
assert(not captured_sql:find("wallet_small", 1, true), captured_sql)

print("ok")
EOF
