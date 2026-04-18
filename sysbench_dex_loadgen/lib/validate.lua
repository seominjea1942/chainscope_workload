local M = {}

local function is_retryable_validation_error(err)
  local message = tostring(err or "")
  if string.find(message, "2013", 1, true) ~= nil and
      string.find(message, "Lost connection to MySQL server during query", 1, true) ~= nil then
    return true
  end

  if string.find(message, "9004", 1, true) ~= nil and
      string.find(message, "Resolve lock timeout", 1, true) ~= nil then
    return true
  end

  local lower_message = string.lower(message)
  if string.find(message, "1105", 1, true) ~= nil and
      string.find(lower_message, "lock wait timeout", 1, true) ~= nil then
    return true
  end

  if string.find(message, "8175", 1, true) ~= nil and
      string.find(lower_message, "memory limit", 1, true) ~= nil then
    return true
  end

  if string.find(message, "1105", 1, true) ~= nil and
      (string.find(lower_message, "memory limit", 1, true) ~= nil or
       string.find(lower_message, "tiflashexception", 1, true) ~= nil or
       string.find(lower_message, "mpp stream", 1, true) ~= nil) then
    return true
  end

  return false
end

local checks = {
  {
    table_name = "tokens",
    count_sql = "SELECT COUNT(*) FROM tokens",
    extra = {
      {
        label = "rows_with_embeddings",
        sql = "SELECT COUNT(*) FROM tokens WHERE embedding IS NOT NULL",
      },
    },
  },
  {
    table_name = "pools",
    count_sql = "SELECT COUNT(*) FROM pools",
    extra = {
      {
        label = "case_split_dex_keys",
        sql = [[
          SELECT COUNT(*)
          FROM (
            SELECT LOWER(dex) AS dex_key
            FROM pools
            WHERE dex IS NOT NULL AND dex <> ''
            GROUP BY LOWER(dex)
            HAVING COUNT(DISTINCT dex) > 1
          ) split_keys
        ]],
      },
      {
        label = "non_positive_price_rows",
        sql = "SELECT COUNT(*) FROM pools WHERE price_usd IS NULL OR price_usd <= 0 OR price_usd > 500",
      },
      {
        label = "non_positive_liquidity_rows",
        sql = "SELECT COUNT(*) FROM pools WHERE liquidity_usd IS NULL OR liquidity_usd <= 0",
      },
      {
        label = "non_positive_volume_rows",
        sql = "SELECT COUNT(*) FROM pools WHERE volume_24h IS NULL OR volume_24h <= 0",
      },
      {
        label = "orphan_tokens",
        sql = [[
          SELECT COUNT(*)
          FROM pools p
          LEFT JOIN tokens tb ON tb.address = p.token_base_address
          LEFT JOIN tokens tq ON tq.address = p.token_quote_address
          WHERE tb.address IS NULL OR tq.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "token_safety",
    count_sql = "SELECT COUNT(*) FROM token_safety",
    extra = {
      {
        label = "orphan_tokens",
        sql = [[
          SELECT COUNT(*)
          FROM token_safety ts
          LEFT JOIN tokens t ON t.address = ts.token_address
          WHERE t.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "price_history",
    count_sql = "SELECT COUNT(*) FROM price_history",
    heavy_count = true,
    extra = {
      {
        label = "distinct_pools",
        sql = "SELECT COUNT(DISTINCT pool_address) FROM price_history",
        heavy = true,
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM price_history ph
          LEFT JOIN pools p ON p.address = ph.pool_address
          WHERE p.address IS NULL
        ]],
        heavy = true,
      },
    },
  },
  {
    table_name = "swap_transactions",
    count_sql = "SELECT COUNT(*) FROM swap_transactions",
    heavy_count = true,
    extra = {
      {
        label = "distinct_wallets",
        sql = "SELECT COUNT(DISTINCT trader_wallet) FROM swap_transactions",
        heavy = true,
      },
      {
        label = "non_positive_amount_rows",
        sql = "SELECT COUNT(*) FROM swap_transactions WHERE base_amount IS NULL OR base_amount <= 0 OR quote_amount IS NULL OR quote_amount <= 0",
        heavy = true,
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM swap_transactions st
          LEFT JOIN pools p ON p.address = st.pool_address
          WHERE p.address IS NULL
        ]],
        heavy = true,
      },
    },
  },
  {
    table_name = "wallet_profiles",
    count_sql = "SELECT COUNT(*) FROM wallet_profiles",
    extra = {
      {
        label = "rows_missing_metrics",
        sql = [[
          SELECT COUNT(*)
          FROM wallet_profiles
          WHERE buy_count IS NULL
             OR sell_count IS NULL
             OR pools_traded IS NULL
             OR avg_trade_size IS NULL
        ]],
      },
      {
        label = "inactive_wallets",
        sql = [[
          SELECT COUNT(*)
          FROM wallet_profiles wp
          LEFT JOIN swap_transactions st ON st.trader_wallet = wp.address
          WHERE st.trader_wallet IS NULL
        ]],
        heavy = true,
      },
    },
  },
  {
    table_name = "defi_events",
    count_sql = "SELECT COUNT(*) FROM defi_events",
    extra = {
      {
        label = "distinct_event_pools",
        sql = "SELECT COUNT(DISTINCT pool_address) FROM defi_events",
      },
      {
        label = "distinct_event_types",
        sql = "SELECT COUNT(DISTINCT event_type) FROM defi_events",
      },
      {
        label = "distinct_descriptions",
        sql = "SELECT COUNT(DISTINCT description) FROM defi_events",
      },
      {
        label = "blank_event_types",
        sql = "SELECT COUNT(*) FROM defi_events WHERE event_type IS NULL OR event_type = ''",
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM defi_events e
          LEFT JOIN pools p ON p.address = e.pool_address
          WHERE e.pool_address IS NOT NULL AND p.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "pool_stats_live",
    count_sql = "SELECT COUNT(*) FROM pool_stats_live",
    extra = {
      {
        label = "missing_pool_rows",
        sql = [[
          SELECT
            GREATEST(
              (SELECT COUNT(*) FROM pools) - (SELECT COUNT(*) FROM pool_stats_live),
              0
            )
        ]],
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM pool_stats_live psl
          LEFT JOIN pools p ON p.address = psl.pool_address
          WHERE p.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "pattern_embeddings",
    count_sql = "SELECT COUNT(*) FROM pattern_embeddings",
  },
  {
    table_name = "pattern_shape_embeddings",
    count_sql = "SELECT COUNT(*) FROM pattern_shape_embeddings",
  },
  {
    table_name = "pool_snapshots",
    count_sql = "SELECT COUNT(*) FROM pool_snapshots",
    extra = {
      {
        label = "distinct_pools",
        sql = "SELECT COUNT(DISTINCT pool_address) FROM pool_snapshots",
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM pool_snapshots ps
          LEFT JOIN pools p ON p.address = ps.pool_address
          WHERE ps.pool_address IS NOT NULL AND p.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "performance_metrics",
    count_sql = "SELECT COUNT(*) FROM performance_metrics",
  },
  {
    table_name = "event_templates",
    count_sql = "SELECT COUNT(*) FROM event_templates",
  },
  {
    table_name = "api_cache",
    count_sql = "SELECT COUNT(*) FROM api_cache",
  },
}

local function scalar(con, sql)
  local ok, value = pcall(con.query_row, con, sql)
  if ok then
    return tonumber(value) or 0
  end

  if is_retryable_validation_error(value) then
    io.stderr:write(string.format(
      "WARN: skipped retryable validation query: %s\n",
      tostring(sql)
    ))
    return "skipped"
  end

  error(value)
end

local function fast_validate_mode()
  local value = os.getenv("VALIDATE_SKIP_HEAVY_FACT_CHECKS")
  if value == nil then
    return false
  end

  value = tostring(value):lower()
  return value == "1" or value == "true" or value == "on" or value == "yes"
end

function M.run(con)
  local results = {}
  local fast_mode = fast_validate_mode()

  print("Validation Summary")
  for _, check in ipairs(checks) do
    local row_count
    if fast_mode and check.heavy_count then
      row_count = "skipped"
    else
      row_count = scalar(con, check.count_sql)
    end
    local row = {
      table_name = check.table_name,
      row_count = row_count,
      metrics = {},
    }

    local metric_parts = {string.format("rows=%s", tostring(row.row_count))}
    for _, extra in ipairs(check.extra or {}) do
      local value
      if fast_mode and extra.heavy then
        value = "skipped"
      else
        value = scalar(con, extra.sql)
      end
      row.metrics[extra.label] = value
      metric_parts[#metric_parts + 1] = string.format("%s=%s", extra.label, tostring(value))
    end

    results[#results + 1] = row
    print(string.format("  %-18s %s", check.table_name .. ":", table.concat(metric_parts, " ")))
  end

  return results
end

return M
