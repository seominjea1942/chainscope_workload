local sql_util = require("sql_util")
local epoch = require("epoch")

local M = {}

local sql_quote = sql_util.quote

-- Read 1: Pool Detail Lookup (point read)
-- Simulates a user opening a pool detail page on a DEX scanner.
-- Hits TiKV row store for fast point reads.
local function pool_detail_lookup(con, state)
  local pool = state.pool_picker(state.rng)
  local result = con:query(string.format(
    "SELECT address, dex, token_base_symbol, token_quote_symbol, " ..
      "price_usd, volume_24h, liquidity_usd, price_change_24h, " ..
      "market_cap, txns_24h_buys, txns_24h_sells " ..
      "FROM pools WHERE address = %s",
    sql_quote(pool.address)
  ))

  if result and result.nrows and result.nrows > 0 then
    result:fetch_row()
  end
end

-- Read 2: Recent Volume Aggregation (range scan + aggregation)
-- Simulates a SQL-console-style analytical query across recent swaps.
local function sql_console_aggregation(con, _, cfg)
  local now_ms = epoch.seconds_to_ms(os.time())
  -- 5-minute window. Was 1h until 2026-04-26: continued data growth
  -- after PR #13 reintroduced TiFlash memory pressure on the same
  -- query (avg 12s under live concurrency, OOM at peak). Shrinking
  -- the window cuts swap_transactions rows scanned ~12x while
  -- preserving the "real-time DEX volume" demo narrative.
  local since_ms = now_ms - (5 * 60 * 1000)

  -- Note: dropped COUNT(DISTINCT st.trader_wallet) in favour of the
  -- cheaper buy/sell breakdown. Under concurrent load (N>=5) the
  -- per-query DISTINCT hash-sets on trader_wallet caused TiFlash MPP
  -- workers to exceed their memory limit and OOM. See PR for
  -- benchmark numbers.
  local result = con:query(string.format(
    "SELECT p.dex, " ..
      "COUNT(*) AS txn_count, " ..
      "SUM(st.usd_value) AS volume_usd, " ..
      "SUM(CASE WHEN st.side='buy'  THEN 1 ELSE 0 END) AS buys, " ..
      "SUM(CASE WHEN st.side='sell' THEN 1 ELSE 0 END) AS sells " ..
      "FROM swap_transactions st " ..
      "JOIN pools p ON p.address = st.pool_address " ..
      "WHERE st.timestamp >= %d " ..
      "GROUP BY p.dex " ..
      "ORDER BY volume_usd DESC " ..
      "LIMIT 10",
    since_ms
  ))

  if result and result.nrows and result.nrows > 0 then
    result:fetch_row()
  end
end

-- Read 3: Screener-style filtered list
-- Simulates the default list page with ranking and live stats.
local function screener_filtered_list(con)
  local result = con:query(
    "SELECT p.address, p.token_base_symbol, p.token_quote_symbol, " ..
      "p.dex, p.price_usd, p.volume_24h, p.liquidity_usd, " ..
      "p.market_cap, p.price_change_24h, " ..
      "COALESCE(psl.txn_count_24h, 0) AS txn_count_24h, " ..
      "COALESCE(psl.buy_sell_ratio, 0) AS buy_sell_ratio " ..
      "FROM pools p " ..
      "LEFT JOIN pool_stats_live psl ON psl.pool_address = p.address " ..
      "WHERE p.liquidity_usd >= 1000 AND p.volume_24h >= 100 " ..
      "ORDER BY p.volume_24h DESC, p.liquidity_usd DESC " ..
      "LIMIT 50"
  )

  if result and result.nrows then
    for _ = 1, result.nrows do
      result:fetch_row()
    end
  end
end

-- Read 4: Candlestick history
local function candlestick_history(con, state)
  local pool = state.pool_picker(state.rng)
  local result = con:query(string.format(
    "SELECT timestamp, open, high, low, close, volume " ..
      "FROM price_history " ..
      "WHERE pool_address = %s " ..
      "ORDER BY timestamp DESC " ..
      "LIMIT 288",
    sql_quote(pool.address)
  ))

  if result and result.nrows then
    for _ = 1, result.nrows do
      result:fetch_row()
    end
  end
end

local function search_autocomplete(con, state)
  local prefix = "SO"
  if state.search_term_picker then
    prefix = tostring(state.search_term_picker(state.rng) or prefix)
  end

  local result = con:query(string.format(
    "SELECT address, symbol, name " ..
      "FROM tokens " ..
      "WHERE symbol LIKE %s OR name LIKE %s " ..
      "ORDER BY symbol ASC " ..
      "LIMIT 10",
    sql_quote(prefix .. "%%"),
    sql_quote(prefix .. "%%")
  ))

  if result and result.nrows then
    for _ = 1, result.nrows do
      result:fetch_row()
    end
  end
end

function M.dispatch_read(con, state, cfg)
  local total_weight = cfg.read_pool_detail_weight
    + cfg.read_aggregation_weight
    + cfg.read_trending_weight
    + (cfg.read_candles_weight or 0)
    + (cfg.read_search_weight or 0)
  if total_weight <= 0 then
    pool_detail_lookup(con, state)
    return 1
  end

  local roll = state.rng:uniform() * total_weight
  local pool_detail_threshold = cfg.read_pool_detail_weight
  local candle_threshold = pool_detail_threshold + (cfg.read_candles_weight or 0)
  local search_threshold = candle_threshold + (cfg.read_search_weight or 0)
  local aggregation_threshold = search_threshold + cfg.read_aggregation_weight

  if roll < pool_detail_threshold then
    pool_detail_lookup(con, state)
  elseif roll < candle_threshold then
    candlestick_history(con, state)
  elseif roll < search_threshold then
    search_autocomplete(con, state)
  elseif roll < aggregation_threshold then
    sql_console_aggregation(con, state, cfg)
  else
    screener_filtered_list(con)
  end

  return 1
end

return M
