#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local db_snapshot = require("db_snapshot")

local function strict_result(rows)
  local index = 0
  return {
    nrows = #rows,
    fetch_row = function()
      index = index + 1
      if index > #rows then
        error("fetch_row called past nrows")
      end
      return rows[index]
    end,
  }
end

local pool_row = {
  "pool-1",
  "raydium",
  "TK1",
  "token-1",
  "SOL",
  "sol-address",
  "0.0123",
  "0.1",
  "0.2",
  "0.3",
  "0.4",
  "100",
  "1000",
  "2000",
  "3000",
  "4000",
  "5000",
  "6000",
  "7",
  "8",
  "9",
  "10",
  "11",
  "12",
  "2026-04-01 00:00:00",
  "2026-04-13 00:00:00",
  "amm",
  "1711929600000",
  "1712966400000",
}

local con = {
  query = function(_, sql)
    if string.find(sql, "FROM tokens ORDER BY address", 1, true) then
      return strict_result({
        {"token-1", "Token One", "TK1", "6", nil, nil, "2026-04-01 00:00:00", "7", "meme"},
      })
    end

    if string.find(sql, "FROM pools ORDER BY address", 1, true) then
      return strict_result({ pool_row })
    end

    if string.find(sql, "STDDEV_POP(close)", 1, true) then
      return strict_result({
        {"pool-1", "2", "1711933200000", "0.0123", "234.56", "0.00065"},
      })
    end

    if string.find(sql, "ROW_NUMBER() OVER (PARTITION BY pool_address", 1, true) then
      return strict_result({})
    end

    error("unexpected query: " .. tostring(sql))
  end,
  query_row = function(_, sql)
    if sql == "SELECT COUNT(*) FROM swap_transactions" then
      return "0"
    end

    if sql == "SELECT COALESCE(MAX(timestamp), 0) FROM swap_transactions" then
      return "0"
    end

    error("unexpected query_row: " .. tostring(sql))
  end,
}

local snapshot = db_snapshot.capture_materialize(con)
assert(#snapshot.tokens == 1, "expected one token")
assert(#snapshot.pools == 1, "expected one pool")
assert(snapshot.price_history_count == 2, string.format("expected two candles, got %s", tostring(snapshot.price_history_count)))
assert(#snapshot.price_history_summary == 1, "expected one summarized pool")
assert(snapshot.price_history_summary[1].latest_close == 0.0123, "expected summarized latest close")
assert(#snapshot.swap_template_samples == 0, "expected empty swap template samples")

print("ok")
EOF
