local epoch = require("epoch")

local M = {}

local function decode_row(raw, columns, numeric_columns)
  local row = {}
  for index, column in ipairs(columns) do
    local value = raw[index]
    if value ~= nil and numeric_columns and numeric_columns[column] then
      value = tonumber(value)
    end
    row[column] = value
  end
  return row
end

local function each_result_row(result, callback)
  if not result then
    return
  end

  if result.nrows ~= nil then
    for _ = 1, tonumber(result.nrows) or 0 do
      local raw = result:fetch_row()
      if not raw then
        break
      end
      callback(raw)
    end
    return
  end

  while true do
    local raw = result:fetch_row()
    if not raw then
      break
    end
    callback(raw)
  end
end

local function fetch_rows(con, sql, columns, numeric_columns)
  local result = con:query(sql)
  local rows = {}

  if not result then
    return rows
  end

  each_result_row(result, function(raw)
    rows[#rows + 1] = decode_row(raw, columns, numeric_columns)
  end)

  return rows
end

local function volatility_score(candles)
  if #candles == 0 then
    return 0
  end

  local closes = {}
  local sum = 0
  for index, candle in ipairs(candles) do
    local value = tonumber(candle.close) or tonumber(candle.open) or 0
    closes[index] = value
    sum = sum + value
  end

  local mean = sum / #closes
  local variance = 0
  for _, value in ipairs(closes) do
    variance = variance + ((value - mean) ^ 2)
  end

  return math.sqrt(variance / #closes)
end

local function latest_close_value(row)
  return tonumber(row.close) or tonumber(row.close_price_usd) or tonumber(row.price_close) or nil
end

local function latest_volume_value(row)
  return tonumber(row.volume) or tonumber(row.volume_24h) or tonumber(row.trade_volume) or 0
end

local function push_price_history_summary(out, pool_address, candles)
  if not pool_address then
    return
  end

  local candle_count = #candles
  local latest = candles[candle_count] or {}
  out[#out + 1] = {
    pool_address = pool_address,
    candle_count = candle_count,
    latest_timestamp = candle_count > 0 and (epoch.normalize_epoch_ms(latest.timestamp) or 0) or 0,
    latest_close = latest_close_value(latest),
    latest_volume = latest_volume_value(latest),
    volatility = volatility_score(candles),
  }
end

local function fetch_tokens(con)
  return fetch_rows(
    con,
    "SELECT address, name, symbol, decimals, logo_url, coingecko_id, created_at, search_popularity, category " ..
      "FROM tokens ORDER BY address",
    {"address", "name", "symbol", "decimals", "logo_url", "coingecko_id", "created_at", "search_popularity", "category"},
    {
      decimals = true,
      search_popularity = true,
    }
  )
end

local function fetch_pools(con)
  return fetch_rows(
    con,
    "SELECT address, dex, token_base_symbol, token_base_address, token_quote_symbol, token_quote_address, " ..
      "price_usd, price_change_5m, price_change_1h, price_change_6h, price_change_24h, " ..
      "volume_5m, volume_1h, volume_6h, volume_24h, liquidity_usd, market_cap, fdv, " ..
      "txns_5m_buys, txns_5m_sells, txns_1h_buys, txns_1h_sells, txns_24h_buys, txns_24h_sells, " ..
      "pool_created_at, last_updated, pool_type, " ..
      epoch.sql_unix_ms("pool_created_at") .. " AS pool_created_at_epoch, " ..
      epoch.sql_unix_ms("last_updated") .. " AS last_updated_epoch " ..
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
      "pool_created_at_epoch",
      "last_updated_epoch",
    },
    {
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
      pool_created_at_epoch = true,
      last_updated_epoch = true,
    }
  )
end

local function max_pool_reference_timestamp(pools)
  local latest_timestamp = 0
  for _, pool in ipairs(pools or {}) do
    latest_timestamp = math.max(
      latest_timestamp,
      epoch.normalize_epoch_ms(pool.last_updated_epoch) or 0,
      epoch.normalize_epoch_ms(pool.pool_created_at_epoch) or 0
    )
  end
  return latest_timestamp
end

local function estimated_candle_count(cfg)
  local interval_min = math.max(1, tonumber((cfg or {}).candle_interval_min) or 1)
  local history_hours = math.max(1, tonumber((cfg or {}).history_hours) or 1)
  return math.max(1, math.floor((history_hours * 60) / interval_min))
end

local function pool_derived_price_history_summary(pools, cfg)
  local rows = {}
  local latest_timestamp = 0
  local candle_count = estimated_candle_count(cfg)

  for _, pool in ipairs(pools or {}) do
    local row_latest_timestamp = math.max(
      epoch.normalize_epoch_ms(pool.last_updated_epoch) or 0,
      epoch.normalize_epoch_ms(pool.pool_created_at_epoch) or 0
    )
    local latest_close = tonumber(pool.price_usd) or 0
    rows[#rows + 1] = {
      pool_address = pool.address,
      candle_count = candle_count,
      latest_timestamp = row_latest_timestamp,
      latest_close = latest_close,
      latest_volume = tonumber(pool.volume_24h) or tonumber(pool.volume_1h) or tonumber(pool.volume_5m) or 0,
      volatility = math.abs(tonumber(pool.price_change_24h) or 0) / 100.0,
    }
    latest_timestamp = math.max(latest_timestamp, row_latest_timestamp)
  end

  return {
    rows = rows,
    count = (#rows * candle_count),
    latest_timestamp = latest_timestamp,
  }
end

local function materialize_price_history_summary_mode(cfg)
  local env_value = os.getenv("MATERIALIZE_PRICE_HISTORY_SUMMARY_MODE")
  if env_value ~= nil and env_value ~= "" then
    return tostring(env_value)
  end
  return tostring((cfg or {}).materialize_price_history_summary_mode or "")
end

function M.summarize_price_history_rows(price_history)
  local ordered = {}
  for index, row in ipairs(price_history or {}) do
    ordered[index] = {
      row = row,
      index = index,
    }
  end

  table.sort(ordered, function(left, right)
    local left_pool = tostring((left.row or {}).pool_address or "")
    local right_pool = tostring((right.row or {}).pool_address or "")
    if left_pool ~= right_pool then
      return left_pool < right_pool
    end

    local left_ts = epoch.normalize_epoch_ms((left.row or {}).timestamp) or 0
    local right_ts = epoch.normalize_epoch_ms((right.row or {}).timestamp) or 0
    if left_ts ~= right_ts then
      return left_ts < right_ts
    end

    return left.index < right.index
  end)

  local rows = {}
  local count = 0
  local latest_timestamp = 0
  local current_pool = nil
  local current_candles = {}

  for _, item in ipairs(ordered) do
    local row = item.row or {}
    local pool_address = tostring(row.pool_address or "")
    if current_pool ~= nil and pool_address ~= current_pool then
      push_price_history_summary(rows, current_pool, current_candles)
      current_candles = {}
    end

    current_pool = pool_address
    current_candles[#current_candles + 1] = row
    count = count + 1
    latest_timestamp = math.max(latest_timestamp, epoch.normalize_epoch_ms(row.timestamp) or 0)
  end

  push_price_history_summary(rows, current_pool, current_candles)

  return {
    rows = rows,
    count = count,
    latest_timestamp = latest_timestamp,
  }
end

function M.summarize_swap_rows(swaps)
  local ordered = {}
  for index, row in ipairs(swaps or {}) do
    ordered[index] = {
      row = row,
      index = index,
    }
  end

  table.sort(ordered, function(left, right)
    local left_ts = epoch.normalize_epoch_ms((left.row or {}).timestamp) or 0
    local right_ts = epoch.normalize_epoch_ms((right.row or {}).timestamp) or 0
    if left_ts ~= right_ts then
      return left_ts < right_ts
    end
    return left.index < right.index
  end)

  local count = 0
  local latest_timestamp = 0
  local samples = {}

  for _, item in ipairs(ordered) do
    local row = item.row or {}
    count = count + 1
    latest_timestamp = math.max(latest_timestamp, epoch.normalize_epoch_ms(row.timestamp) or 0)

    local pool_address = tostring(row.pool_address or "")
    if pool_address ~= "" and samples[pool_address] == nil then
      samples[pool_address] = {
        pool_address = pool_address,
        signature = row.signature,
        trader_wallet = row.trader_wallet,
      }
    end
  end

  local template_samples = {}
  for _, sample in pairs(samples) do
    template_samples[#template_samples + 1] = sample
  end
  table.sort(template_samples, function(left, right)
    return tostring(left.pool_address or "") < tostring(right.pool_address or "")
  end)

  return {
    count = count,
    latest_timestamp = latest_timestamp,
    template_samples = template_samples,
  }
end

function M.stream_price_history_summary(con)
  local rows = fetch_rows(
    con,
    [[
      WITH summary AS (
        SELECT
          pool_address,
          COUNT(*) AS candle_count,
          MAX(timestamp) AS latest_timestamp,
          STDDEV_POP(close) AS volatility
        FROM price_history
        GROUP BY pool_address
      ),
      latest AS (
        SELECT
          pool_address,
          close AS latest_close,
          volume AS latest_volume,
          ROW_NUMBER() OVER (PARTITION BY pool_address ORDER BY timestamp DESC, id DESC) AS row_num
        FROM price_history
      )
      SELECT
        summary.pool_address,
        summary.candle_count,
        summary.latest_timestamp,
        latest.latest_close,
        latest.latest_volume,
        summary.volatility
      FROM summary
      JOIN latest
        ON latest.pool_address = summary.pool_address
       AND latest.row_num = 1
      ORDER BY summary.pool_address
    ]],
    {
      "pool_address",
      "candle_count",
      "latest_timestamp",
      "latest_close",
      "latest_volume",
      "volatility",
    },
    {
      candle_count = true,
      latest_timestamp = true,
      latest_close = true,
      latest_volume = true,
      volatility = true,
    }
  )

  local count = 0
  local latest_timestamp = 0
  for _, row in ipairs(rows) do
    count = count + (tonumber(row.candle_count) or 0)
    latest_timestamp = math.max(latest_timestamp, epoch.normalize_epoch_ms(row.latest_timestamp) or 0)
  end

  return {
    rows = rows,
    count = count,
    latest_timestamp = latest_timestamp,
  }
end

function M.capture(con)
  local tokens = fetch_tokens(con)
  local pools = fetch_pools(con)

  local price_history = fetch_rows(
    con,
    "SELECT pool_address, timestamp, open, high, low, close, volume " ..
      "FROM price_history ORDER BY pool_address, timestamp",
    {"pool_address", "timestamp", "open", "high", "low", "close", "volume"},
    {
      timestamp = true,
      open = true,
      high = true,
      low = true,
      close = true,
      volume = true,
    }
  )

  local swaps = fetch_rows(
    con,
    "SELECT signature, timestamp, pool_address, dex, side, base_amount, quote_amount, usd_value, trader_wallet " ..
      "FROM swap_transactions ORDER BY timestamp",
    {"signature", "timestamp", "pool_address", "dex", "side", "base_amount", "quote_amount", "usd_value", "trader_wallet"},
    {
      timestamp = true,
      base_amount = true,
      quote_amount = true,
      usd_value = true,
    }
  )

  return {
    tokens = tokens,
    pools = pools,
    price_history = price_history,
    swaps = swaps,
    swap_transactions = swaps,
  }
end

function M.capture_materialize(con, cfg)
  local pools = fetch_pools(con)
  local reference_timestamp = max_pool_reference_timestamp(pools)
  local retry_count = tonumber((cfg or {})._materialize_retry_count) or 0
  local summary_mode = materialize_price_history_summary_mode(cfg)
  local price_summary
  local swap_count
  local swap_latest_timestamp
  local swap_template_samples

  if summary_mode == "pools" or retry_count > 0 then
    io.stderr:write(string.format(
      "WARN: using pool-derived price_history summary for materialize run-id=%s mode=%s retry=%d\n",
      tostring((cfg or {}).run_id or ""),
      summary_mode ~= "" and summary_mode or "auto",
      retry_count
    ))
    price_summary = pool_derived_price_history_summary(pools, cfg)
    swap_count = tonumber((cfg or {}).swap_count) or 0
    swap_latest_timestamp = math.max(
      price_summary.latest_timestamp or 0,
      reference_timestamp
    )
    swap_template_samples = {}
  else
    price_summary = M.stream_price_history_summary(con)
    swap_count = tonumber(con:query_row("SELECT COUNT(*) FROM swap_transactions")) or 0
    swap_latest_timestamp = epoch.normalize_epoch_ms(tonumber(con:query_row("SELECT COALESCE(MAX(timestamp), 0) FROM swap_transactions")) or 0) or 0
    swap_template_samples = fetch_rows(
      con,
      [[
        SELECT pool_address, signature, trader_wallet
        FROM (
          SELECT
            pool_address,
            signature,
            trader_wallet,
            ROW_NUMBER() OVER (PARTITION BY pool_address ORDER BY timestamp ASC, id ASC) AS row_num
          FROM swap_transactions
          WHERE pool_address IS NOT NULL AND pool_address <> ''
        ) ranked
        WHERE row_num = 1
        ORDER BY pool_address
      ]],
      {"pool_address", "signature", "trader_wallet"}
    )
  end

  return {
    tokens = fetch_tokens(con),
    pools = pools,
    price_history_summary = price_summary.rows,
    price_history_count = price_summary.count,
    price_history_latest_timestamp = price_summary.latest_timestamp,
    reference_timestamp = reference_timestamp,
    swap_count = swap_count,
    swap_latest_timestamp = swap_latest_timestamp,
    swap_template_samples = swap_template_samples,
  }
end

return M
