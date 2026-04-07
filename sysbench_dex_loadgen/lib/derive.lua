local M = {}
local epoch = require("epoch")

local function hot_event_limit(cfg)
  local event_count = math.max(0, tonumber((cfg or {}).event_count) or 0)
  local hot_pool_count = math.max(0, tonumber((cfg or {}).hot_pool_count) or 0)
  return math.min(event_count, hot_pool_count)
end

local function remaining_event_limit(cfg, used)
  local event_count = math.max(0, tonumber((cfg or {}).event_count) or 0)
  return math.max(0, event_count - math.max(0, used or 0))
end

function M.seed_wallet_profiles(con, cfg)
  con:query("DELETE FROM wallet_profiles")

  con:query(string.format([[
    REPLACE INTO wallet_profiles
      (address, label, total_volume, trade_count, buy_count, sell_count,
       pools_traded, avg_trade_size, first_seen, last_seen)
    SELECT
      ranked.address,
      ranked.label,
      ranked.total_volume,
      ranked.trade_count,
      ranked.buy_count,
      ranked.sell_count,
      ranked.pools_traded,
      ranked.avg_trade_size,
      ranked.first_seen,
      ranked.last_seen
    FROM (
      SELECT
        st.trader_wallet AS address,
        CASE
          WHEN SUM(st.usd_value) >= 25000 THEN 'whale'
          WHEN COUNT(*) >= 40 THEN 'bot'
          WHEN SUM(st.usd_value) >= 5000 THEN 'smart_money'
          WHEN COUNT(*) >= 12 THEN 'active_trader'
          ELSE 'retail'
        END AS label,
        ROUND(SUM(st.usd_value), 2) AS total_volume,
        COUNT(*) AS trade_count,
        SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) AS buy_count,
        SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count,
        COUNT(DISTINCT st.pool_address) AS pools_traded,
        ROUND(AVG(st.usd_value), 2) AS avg_trade_size,
        MIN(st.timestamp) AS first_seen,
        MAX(st.timestamp) AS last_seen
      FROM swap_transactions st
      GROUP BY st.trader_wallet
    ) ranked
    ORDER BY ranked.total_volume DESC, ranked.trade_count DESC
    LIMIT %d
  ]], cfg.wallet_count))

  return con:query_row("SELECT COUNT(*) FROM wallet_profiles")
end

function M.seed_pool_stats(con)
  con:query("DELETE FROM pool_stats_live")

  con:query([[
    REPLACE INTO pool_stats_live
      (pool_address, txn_count_24h, unique_traders_24h, buy_count_24h, sell_count_24h, buy_sell_ratio, updated_at)
    SELECT
      st.pool_address,
      COUNT(*) AS txn_count_24h,
      COUNT(DISTINCT st.trader_wallet) AS unique_traders_24h,
      SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) AS buy_count_24h,
      SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count_24h,
      ROUND(
        CASE
          WHEN SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) = 0
            THEN SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END)
          ELSE
            SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) /
            SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END)
        END,
        4
      ) AS buy_sell_ratio,
      UTC_TIMESTAMP() AS updated_at
    FROM swap_transactions st
    WHERE st.timestamp >= COALESCE(
      (SELECT MAX(timestamp) FROM swap_transactions),
      0
    ) - 86400000
    GROUP BY st.pool_address
  ]])

  return con:query_row("SELECT COUNT(*) FROM pool_stats_live")
end

function M.seed_events(con, cfg)
  con:query("DELETE FROM defi_events")

  local hotspot_limit = hot_event_limit(cfg)
  if hotspot_limit > 0 then
    con:query(string.format([[
      INSERT INTO defi_events
        (event_type, severity, description, timestamp, pool_address, dex, trader_wallet, usd_value, created_at)
      SELECT
        'swap' AS event_type,
        CASE
          WHEN ABS(COALESCE(ranked.price_change_24h, 0)) >= 25 THEN 'high'
          ELSE 'medium'
        END AS severity,
        CONCAT('Hot pool momentum on ', ranked.token_base_symbol, '/', ranked.token_quote_symbol, ' via ', ranked.dex) AS description,
        ]] .. epoch.sql_unix_ms("COALESCE(ranked.last_updated, UTC_TIMESTAMP())") .. [[ AS timestamp,
        ranked.address AS pool_address,
        ranked.dex AS dex,
        NULL AS trader_wallet,
        ranked.volume_24h AS usd_value,
        UTC_TIMESTAMP() AS created_at
      FROM (
        SELECT
          p.address,
          p.dex,
          p.token_base_symbol,
          p.token_quote_symbol,
          p.volume_24h,
          p.price_change_24h,
          p.last_updated
        FROM pools p
        ORDER BY p.volume_24h DESC, p.liquidity_usd DESC, p.address
        LIMIT %d
      ) ranked
    ]], hotspot_limit))
  end

  local ranked_limit = remaining_event_limit(cfg, hotspot_limit)
  if ranked_limit > 0 then
    con:query(string.format([[
      INSERT INTO defi_events
        (event_type, severity, description, timestamp, pool_address, dex, trader_wallet, usd_value, created_at)
      SELECT
        ranked.event_type,
        ranked.severity,
        ranked.description,
        ranked.timestamp,
        ranked.pool_address,
        ranked.dex,
        ranked.trader_wallet,
        ranked.usd_value,
        UTC_TIMESTAMP() AS created_at
      FROM (
        SELECT
          CASE
            WHEN wp.label = 'smart_money' THEN 'smart_money'
            WHEN st.usd_value >= 20000 THEN 'whale'
            ELSE 'large_trade'
          END AS event_type,
          CASE
            WHEN st.usd_value >= 25000 THEN 'critical'
            WHEN st.usd_value >= 10000 THEN 'high'
            ELSE 'medium'
          END AS severity,
          CONCAT('Large ', st.side, ' on ', st.pool_address, ' by ', st.trader_wallet) AS description,
          st.timestamp AS timestamp,
          st.pool_address AS pool_address,
          st.dex AS dex,
          st.trader_wallet AS trader_wallet,
          st.usd_value AS usd_value
        FROM swap_transactions st
        LEFT JOIN wallet_profiles wp ON wp.address = st.trader_wallet
        WHERE st.usd_value >= 5000

        UNION ALL

        SELECT
          'new_pool' AS event_type,
          CASE
            WHEN ABS(COALESCE(p.price_change_24h, 0)) >= 25 THEN 'high'
            ELSE 'medium'
          END AS severity,
          CONCAT('New pool momentum on ', p.token_base_symbol, '/', p.token_quote_symbol, ' via ', p.dex) AS description,
          ]] .. epoch.sql_unix_ms("p.pool_created_at") .. [[ AS timestamp,
          p.address AS pool_address,
          p.dex AS dex,
          NULL AS trader_wallet,
          p.liquidity_usd AS usd_value
        FROM pools p
        WHERE p.pool_created_at >= UTC_TIMESTAMP() - INTERVAL 72 HOUR
      ) ranked
      ORDER BY ranked.usd_value DESC, ranked.timestamp DESC
      LIMIT %d
    ]], ranked_limit))
  end

  return con:query_row("SELECT COUNT(*) FROM defi_events")
end

function M.refresh_live_tables(con, cfg)
  local wallet_profiles = M.seed_wallet_profiles(con, cfg)
  local pool_stats = M.seed_pool_stats(con)
  local events = M.seed_events(con, cfg)
  return wallet_profiles, pool_stats, events
end

return M
