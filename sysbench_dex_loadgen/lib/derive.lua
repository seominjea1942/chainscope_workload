local M = {}

function M.seed_wallet_profiles(con, cfg)
  con:query("DELETE FROM wallet_profiles")

  con:query(string.format([[
    INSERT INTO wallet_profiles
      (address, label, total_volume, trade_count, buy_count, sell_count, pools_traded, avg_trade_size, first_seen, last_seen)
    SELECT
      ranked.address,
      CASE
        WHEN ranked.total_volume >= 25000 THEN 'whale'
        WHEN ranked.pools_traded >= 6 AND ranked.avg_trade_size >= 500 THEN 'smart_money'
        WHEN ranked.trade_count >= 40 AND ranked.avg_trade_size < 100 THEN 'bot'
        WHEN ranked.trade_count >= 12 THEN 'active_trader'
        ELSE 'retail'
      END AS label,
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
        ROUND(SUM(st.usd_value), 2) AS total_volume,
        COUNT(*) AS trade_count,
        SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) AS buy_count,
        SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count,
        COUNT(DISTINCT st.pool_address) AS pools_traded,
        ROUND(AVG(st.usd_value), 2) AS avg_trade_size,
        MIN(st.timestamp) AS first_seen,
        MAX(st.timestamp) AS last_seen
      FROM swap_transactions st
      WHERE st.trader_wallet IS NOT NULL AND st.trader_wallet <> ''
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
    INSERT INTO pool_stats_live
      (pool_address, txn_count_24h, unique_traders_24h, buy_count_24h, sell_count_24h, buy_sell_ratio, updated_at)
    SELECT
      p.address AS pool_address,
      COALESCE(agg.txn_count_24h, 0) AS txn_count_24h,
      COALESCE(agg.unique_traders_24h, 0) AS unique_traders_24h,
      COALESCE(agg.buy_count_24h, 0) AS buy_count_24h,
      COALESCE(agg.sell_count_24h, 0) AS sell_count_24h,
      CASE
        WHEN COALESCE(agg.sell_count_24h, 0) = 0 THEN COALESCE(agg.buy_count_24h, 0)
        ELSE ROUND(agg.buy_count_24h / agg.sell_count_24h, 4)
      END AS buy_sell_ratio,
      UTC_TIMESTAMP() AS updated_at
    FROM pools p
    LEFT JOIN (
      SELECT
        st.pool_address,
        COUNT(*) AS txn_count_24h,
        COUNT(DISTINCT st.trader_wallet) AS unique_traders_24h,
        SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) AS buy_count_24h,
        SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count_24h
      FROM swap_transactions st
      WHERE st.timestamp >= UNIX_TIMESTAMP(UTC_TIMESTAMP() - INTERVAL 24 HOUR)
      GROUP BY st.pool_address
    ) agg
      ON agg.pool_address = p.address
  ]])

  return con:query_row("SELECT COUNT(*) FROM pool_stats_live")
end

function M.seed_events(con, cfg)
  con:query("DELETE FROM defi_events")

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
        UNIX_TIMESTAMP(p.pool_created_at) AS timestamp,
        p.address AS pool_address,
        p.dex AS dex,
        NULL AS trader_wallet,
        p.liquidity_usd AS usd_value
      FROM pools p
      WHERE p.pool_created_at >= UTC_TIMESTAMP() - INTERVAL 72 HOUR
    ) ranked
    ORDER BY ranked.usd_value DESC, ranked.timestamp DESC
    LIMIT %d
  ]], cfg.event_count))

  return con:query_row("SELECT COUNT(*) FROM defi_events")
end

function M.refresh_live_tables(con, cfg)
  local wallet_profiles = M.seed_wallet_profiles(con, cfg)
  local pool_stats = M.seed_pool_stats(con)
  local events = M.seed_events(con, cfg)
  return wallet_profiles, pool_stats, events
end

return M
