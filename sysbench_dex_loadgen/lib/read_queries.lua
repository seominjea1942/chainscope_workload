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
-- Simulates real-time volume/txn stats for a pool detail page.
-- Benefits from TiFlash columnar store for analytical aggregation.
local function recent_volume_aggregation(con, state, cfg)
  local pool = state.pool_picker(state.rng)
  local interval_ms = cfg.candle_interval_min * 60 * 1000
  local now_ms = epoch.seconds_to_ms(os.time())
  local since_ms = now_ms - interval_ms

  local result = con:query(string.format(
    "SELECT COUNT(*) AS txn_count, " ..
      "SUM(usd_value) AS volume_usd, " ..
      "COUNT(DISTINCT trader_wallet) AS unique_wallets " ..
      "FROM swap_transactions " ..
      "WHERE pool_address = %s AND timestamp >= %d",
    sql_quote(pool.address),
    since_ms
  ))

  if result and result.nrows and result.nrows > 0 then
    result:fetch_row()
  end
end

-- Read 3a: Trending Pools — light mode
-- Simple ORDER BY on pools table. Fast, realistic for cached rankings.
local function trending_pools_light(con)
  local result = con:query(
    "SELECT address, token_base_symbol, token_quote_symbol, " ..
      "dex, volume_24h, liquidity_usd, price_change_24h " ..
      "FROM pools " ..
      "ORDER BY volume_24h DESC " ..
      "LIMIT 20"
  )

  if result and result.nrows then
    for _ = 1, result.nrows do
      result:fetch_row()
    end
  end
end

-- Read 3b: Trending Pools — heavy mode
-- JOIN with swap_transactions for real-time ranking.
-- Best for testing TiFlash HTAP analytical queries.
local function trending_pools_heavy(con)
  local now_ms = epoch.seconds_to_ms(os.time())
  local one_hour_ago_ms = now_ms - (60 * 60 * 1000)

  local result = con:query(string.format(
    "SELECT p.address, p.token_base_symbol, p.token_quote_symbol, " ..
      "COALESCE(s.volume_usd, 0) AS recent_volume, " ..
      "COALESCE(s.txn_count, 0) AS recent_txns " ..
      "FROM pools p " ..
      "LEFT JOIN (" ..
      "  SELECT pool_address, " ..
      "         SUM(usd_value) AS volume_usd, " ..
      "         COUNT(*) AS txn_count " ..
      "  FROM swap_transactions " ..
      "  WHERE timestamp >= %d " ..
      "  GROUP BY pool_address" ..
      ") s ON p.address = s.pool_address " ..
      "ORDER BY recent_volume DESC " ..
      "LIMIT 20",
    one_hour_ago_ms
  ))

  if result and result.nrows then
    for _ = 1, result.nrows do
      result:fetch_row()
    end
  end
end

local function trending_pools(con, state, cfg)
  if cfg.read_trending_mode == "heavy" then
    trending_pools_heavy(con)
  else
    trending_pools_light(con)
  end
end

function M.dispatch_read(con, state, cfg)
  local total_weight = cfg.read_pool_detail_weight
    + cfg.read_aggregation_weight
    + cfg.read_trending_weight
  local roll = state.rng:uniform() * total_weight
  local pool_detail_threshold = cfg.read_pool_detail_weight
  local aggregation_threshold = pool_detail_threshold + cfg.read_aggregation_weight

  if roll < pool_detail_threshold then
    pool_detail_lookup(con, state)
  elseif roll < aggregation_threshold then
    recent_volume_aggregation(con, state, cfg)
  else
    trending_pools(con, state, cfg)
  end
end

return M
