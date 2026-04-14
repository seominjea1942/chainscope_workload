#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local read_queries = require("read_queries")

local function assert_contains(haystack, needle, label)
  assert(string.find(haystack, needle, 1, true), string.format("%s missing %s in %s", label, needle, haystack))
end

local pool = {
  address = "pool_live_read",
}

local state = {
  rng = {
    uniform = function()
      return 0.0
    end,
  },
  pool_picker = function()
    return pool
  end,
  search_term_picker = function()
    return "SO"
  end,
}

local function run_case(cfg)
  local queries = {}
  local con = {}

  function con:query(sql)
    queries[#queries + 1] = sql
    return {
      nrows = 1,
      fetch_row = function()
        return true
      end,
    }
  end

  read_queries.dispatch_read(con, state, cfg)
  assert(#queries == 1, "expected one query")
  return queries[1]
end

local screener_sql = run_case({
  read_pool_detail_weight = 0,
  read_aggregation_weight = 0,
  read_trending_weight = 1,
  read_candles_weight = 0,
  read_search_weight = 0,
  candle_interval_min = 5,
})
assert_contains(screener_sql, "FROM pools p", "screener")
assert_contains(screener_sql, "LEFT JOIN pool_stats_live psl", "screener")

local detail_sql = run_case({
  read_pool_detail_weight = 1,
  read_aggregation_weight = 0,
  read_trending_weight = 0,
  read_candles_weight = 0,
  read_search_weight = 0,
  candle_interval_min = 5,
})
assert_contains(detail_sql, "FROM pools WHERE address =", "pool detail")

local candle_sql = run_case({
  read_pool_detail_weight = 0,
  read_aggregation_weight = 0,
  read_trending_weight = 0,
  read_candles_weight = 1,
  read_search_weight = 0,
  candle_interval_min = 5,
})
assert_contains(candle_sql, "FROM price_history", "candles")
assert_contains(candle_sql, "ORDER BY timestamp DESC", "candles")

local search_sql = run_case({
  read_pool_detail_weight = 0,
  read_aggregation_weight = 0,
  read_trending_weight = 0,
  read_candles_weight = 0,
  read_search_weight = 1,
  candle_interval_min = 5,
})
assert_contains(search_sql, "LIKE", "search")
assert_contains(search_sql, "FROM tokens", "search")

local sql_console_sql = run_case({
  read_pool_detail_weight = 0,
  read_aggregation_weight = 1,
  read_trending_weight = 0,
  read_candles_weight = 0,
  read_search_weight = 0,
  candle_interval_min = 5,
})
assert_contains(sql_console_sql, "FROM swap_transactions st", "sql console")
assert_contains(sql_console_sql, "GROUP BY p.dex", "sql console")

print("ok")
EOF
