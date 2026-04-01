local M = {}

local function fetch_rows(con, sql, columns, numeric_columns)
  local result = con:query(sql)
  local rows = {}

  if not result then
    return rows
  end

  for _ = 1, (result.nrows or 0) do
    local raw = result:fetch_row()
    if not raw then
      break
    end

    local row = {}
    for index, column in ipairs(columns) do
      local value = raw[index]
      if value ~= nil and numeric_columns and numeric_columns[column] then
        value = tonumber(value)
      end
      row[column] = value
    end
    rows[#rows + 1] = row
  end

  return rows
end

function M.capture(con)
  local numeric_token_columns = {
    decimals = true,
    search_popularity = true,
  }
  local numeric_pool_columns = {
    price_usd = true,
    price_change_5m = true,
    price_change_1h = true,
    price_change_6h = true,
    price_change_24h = true,
    volume_5m = true,
    volume_1h = true,
    volume_6h = true,
    volume_24h = true,
    liquidity_usd = true,
    market_cap = true,
    fdv = true,
    txns_5m_buys = true,
    txns_5m_sells = true,
    txns_1h_buys = true,
    txns_1h_sells = true,
    txns_24h_buys = true,
    txns_24h_sells = true,
  }
  local numeric_price_columns = {
    timestamp = true,
    open = true,
    high = true,
    low = true,
    close = true,
    volume = true,
  }
  local numeric_swap_columns = {
    timestamp = true,
    base_amount = true,
    quote_amount = true,
    usd_value = true,
  }

  local tokens = fetch_rows(
    con,
    "SELECT address, name, symbol, decimals, logo_url, coingecko_id, created_at, search_popularity, category " ..
      "FROM tokens ORDER BY address",
    {"address", "name", "symbol", "decimals", "logo_url", "coingecko_id", "created_at", "search_popularity", "category"},
    numeric_token_columns
  )

  local pools = fetch_rows(
    con,
    "SELECT address, dex, token_base_symbol, token_base_address, token_quote_symbol, token_quote_address, " ..
      "price_usd, price_change_5m, price_change_1h, price_change_6h, price_change_24h, " ..
      "volume_5m, volume_1h, volume_6h, volume_24h, liquidity_usd, market_cap, fdv, " ..
      "txns_5m_buys, txns_5m_sells, txns_1h_buys, txns_1h_sells, txns_24h_buys, txns_24h_sells, " ..
      "pool_created_at, last_updated, pool_type " ..
      "FROM pools ORDER BY address",
    {
      "address",
      "dex",
      "token_base_symbol",
      "token_base_address",
      "token_quote_symbol",
      "token_quote_address",
      "price_usd",
      "price_change_5m",
      "price_change_1h",
      "price_change_6h",
      "price_change_24h",
      "volume_5m",
      "volume_1h",
      "volume_6h",
      "volume_24h",
      "liquidity_usd",
      "market_cap",
      "fdv",
      "txns_5m_buys",
      "txns_5m_sells",
      "txns_1h_buys",
      "txns_1h_sells",
      "txns_24h_buys",
      "txns_24h_sells",
      "pool_created_at",
      "last_updated",
      "pool_type",
    },
    numeric_pool_columns
  )

  local price_history = fetch_rows(
    con,
    "SELECT pool_address, timestamp, open, high, low, close, volume " ..
      "FROM price_history ORDER BY pool_address, timestamp",
    {"pool_address", "timestamp", "open", "high", "low", "close", "volume"},
    numeric_price_columns
  )

  local swaps = fetch_rows(
    con,
    "SELECT signature, timestamp, pool_address, dex, side, base_amount, quote_amount, usd_value, trader_wallet " ..
      "FROM swap_transactions ORDER BY timestamp",
    {"signature", "timestamp", "pool_address", "dex", "side", "base_amount", "quote_amount", "usd_value", "trader_wallet"},
    numeric_swap_columns
  )

  return {
    tokens = tokens,
    pools = pools,
    price_history = price_history,
    swaps = swaps,
    swap_transactions = swaps,
  }
end

return M
