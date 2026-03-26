local M = {}

local checks = {
  {
    table_name = "tokens",
    count_sql = "SELECT COUNT(*) FROM tokens",
  },
  {
    table_name = "pools",
    count_sql = "SELECT COUNT(*) FROM pools",
    extra = {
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
    extra = {
      {
        label = "distinct_pools",
        sql = "SELECT COUNT(DISTINCT pool_address) FROM price_history",
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM price_history ph
          LEFT JOIN pools p ON p.address = ph.pool_address
          WHERE p.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "swap_transactions",
    count_sql = "SELECT COUNT(*) FROM swap_transactions",
    extra = {
      {
        label = "distinct_wallets",
        sql = "SELECT COUNT(DISTINCT trader_wallet) FROM swap_transactions",
      },
      {
        label = "orphan_pools",
        sql = [[
          SELECT COUNT(*)
          FROM swap_transactions st
          LEFT JOIN pools p ON p.address = st.pool_address
          WHERE p.address IS NULL
        ]],
      },
    },
  },
  {
    table_name = "wallet_profiles",
    count_sql = "SELECT COUNT(*) FROM wallet_profiles",
    extra = {
      {
        label = "inactive_wallets",
        sql = [[
          SELECT COUNT(*)
          FROM wallet_profiles wp
          LEFT JOIN swap_transactions st ON st.trader_wallet = wp.wallet_address
          WHERE st.trader_wallet IS NULL
        ]],
      },
    },
  },
  {
    table_name = "defi_events",
    count_sql = "SELECT COUNT(*) FROM defi_events",
    extra = {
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
}

local function scalar(con, sql)
  return tonumber(con:query_row(sql)) or 0
end

function M.run(con)
  local results = {}

  print("Validation Summary")
  for _, check in ipairs(checks) do
    local row = {
      table_name = check.table_name,
      row_count = scalar(con, check.count_sql),
      metrics = {},
    }

    local metric_parts = {string.format("rows=%d", row.row_count)}
    for _, extra in ipairs(check.extra or {}) do
      local value = scalar(con, extra.sql)
      row.metrics[extra.label] = value
      metric_parts[#metric_parts + 1] = string.format("%s=%d", extra.label, value)
    end

    results[#results + 1] = row
    print(string.format("  %-18s %s", check.table_name .. ":", table.concat(metric_parts, " ")))
  end

  return results
end

return M
