#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

package.preload["bit32"] = function()
  local bit32 = {}

  function bit32.band(a, b)
    return (a & b) & 0xFFFFFFFF
  end

  function bit32.bxor(a, b)
    return (a ~ b) & 0xFFFFFFFF
  end

  function bit32.bnot(a)
    return (~a) & 0xFFFFFFFF
  end

  function bit32.rshift(a, n)
    return (a >> n) & 0xFFFFFFFF
  end

  return bit32
end

local history = require("history")

local sql_calls = {}
local con = {}

function con:query(sql)
  sql_calls[#sql_calls + 1] = sql
  return true
end

local state = {
  rng = {
    uniform = function()
      return 0.5
    end,
  },
  pools = {
    {address = "pool01", price_usd = 1.0, volume_24h = 1000},
    {address = "pool02", price_usd = 1.0, volume_24h = 1000},
    {address = "pool03", price_usd = 1.0, volume_24h = 1000},
    {address = "pool04", price_usd = 1.0, volume_24h = 1000},
    {address = "pool05", price_usd = 1.0, volume_24h = 1000},
    {address = "pool06", price_usd = 1.0, volume_24h = 1000},
  },
  candle_counter = 0,
  candle_batch_size = 4,
}

local rows = history.append_recent_candles_shard(con, {
  candle_interval_min = 5,
}, state, 6, 3, 1)

assert(rows == 2, string.format("expected 2 candle rows, got %s", tostring(rows)))
assert(#sql_calls == 2, string.format("expected delete+insert, got %d statements", #sql_calls))
assert(string.find(sql_calls[1], "'pool03'", 1, true), sql_calls[1])
assert(string.find(sql_calls[1], "'pool04'", 1, true), sql_calls[1])
assert(not string.find(sql_calls[1], "'pool01'", 1, true), sql_calls[1])
assert(not string.find(sql_calls[1], "'pool06'", 1, true), sql_calls[1])
assert(string.find(sql_calls[2], "'pool03'", 1, true), sql_calls[2])
assert(string.find(sql_calls[2], "'pool04'", 1, true), sql_calls[2])

print("ok")
EOF
