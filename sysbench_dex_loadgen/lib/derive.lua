local M = {}

function M.seed_wallet_profiles(con, cfg)
  con:query("DELETE FROM wallet_profiles")

  con:query(string.format([[
    INSERT INTO wallet_profiles
      (wallet_address, label, trade_count, total_volume_usd, realized_pnl_usd, last_active_at, updated_at)
    SELECT
      ranked.wallet_address,
      ranked.label,
      ranked.trade_count,
      ranked.total_volume_usd,
      ranked.realized_pnl_usd,
      ranked.last_active_at,
      ranked.updated_at
    FROM (
      SELECT
        st.trader_wallet AS wallet_address,
        CASE
          WHEN SUM(st.usd_value) >= 25000 THEN 'whale'
          WHEN COUNT(*) >= 40 THEN 'bot'
          WHEN SUM(st.usd_value) >= 5000 THEN 'smart_money'
          WHEN COUNT(*) >= 12 THEN 'active_trader'
          ELSE 'retail'
        END AS label,
        COUNT(*) AS trade_count,
        ROUND(SUM(st.usd_value), 2) AS total_volume_usd,
        ROUND(SUM(CASE WHEN st.side = 'sell' THEN st.usd_value * 0.03 ELSE -st.usd_value * 0.01 END), 2) AS realized_pnl_usd,
        MAX(st.block_time) AS last_active_at,
        UTC_TIMESTAMP() AS updated_at
      FROM swap_transactions st
      GROUP BY st.trader_wallet
    ) ranked
    ORDER BY ranked.total_volume_usd DESC, ranked.trade_count DESC
    LIMIT %d
  ]], cfg.wallet_count))

  return con:query_row("SELECT COUNT(*) FROM wallet_profiles")
end

function M.seed_events(con, cfg)
  con:query("DELETE FROM defi_events")

  con:query(string.format([[
    INSERT INTO defi_events
      (event_id, event_type, pool_address, wallet_address, severity, headline, usd_value, occurred_at, created_at)
    SELECT
      ranked.event_id,
      ranked.event_type,
      ranked.pool_address,
      ranked.wallet_address,
      ranked.severity,
      ranked.headline,
      ranked.usd_value,
      ranked.occurred_at,
      ranked.created_at
    FROM (
      SELECT
        CONCAT('evt_swap_', st.tx_id) AS event_id,
        CASE
          WHEN wp.label = 'smart_money' THEN 'smart_money_entry'
          ELSE 'whale_trade'
        END AS event_type,
        st.pool_address AS pool_address,
        st.trader_wallet AS wallet_address,
        CASE
          WHEN st.usd_value >= 20000 THEN 'critical'
          WHEN st.usd_value >= 10000 THEN 'high'
          ELSE 'medium'
        END AS severity,
        CONCAT('Large ', st.side, ' on ', st.pool_address, ' by ', st.trader_wallet) AS headline,
        st.usd_value AS usd_value,
        st.block_time AS occurred_at,
        st.created_at AS created_at
      FROM swap_transactions st
      LEFT JOIN wallet_profiles wp ON wp.wallet_address = st.trader_wallet
      WHERE st.usd_value >= 5000

      UNION ALL

      SELECT
        CONCAT('evt_new_pool_', p.address) AS event_id,
        'new_pool' AS event_type,
        p.address AS pool_address,
        NULL AS wallet_address,
        CASE
          WHEN p.heat_score >= 1.0 THEN 'high'
          ELSE 'medium'
        END AS severity,
        CONCAT('New pool momentum on ', p.address) AS headline,
        p.liquidity_usd AS usd_value,
        p.created_at AS occurred_at,
        p.created_at AS created_at
      FROM pools p
      WHERE p.age_hours <= 72
    ) ranked
    ORDER BY ranked.usd_value DESC, ranked.occurred_at DESC
    LIMIT %d
  ]], cfg.event_count))

  return con:query_row("SELECT COUNT(*) FROM defi_events")
end

function M.refresh_live_tables(con, cfg)
  local wallet_profiles = M.seed_wallet_profiles(con, cfg)
  local events = M.seed_events(con, cfg)
  return wallet_profiles, events
end

return M
