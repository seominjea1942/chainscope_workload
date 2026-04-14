local sql_util = require("sql_util")
local epoch = require("epoch")
local synthetic_identity = require("synthetic_identity")

local M = {}

local sql_quote = sql_util.quote
local sql_value = sql_util.value

local function normalize_epoch(value)
  return epoch.normalize_epoch_ms(value)
end

local function epoch_to_datetime(value)
  local timestamp = epoch.epoch_ms_to_datetime(value)
  if timestamp == nil then
    return value
  end
  return timestamp
end

local function fallback_epoch_ms()
  return epoch.seconds_to_ms(os.time()) or 0
end

local function summary_recorded_at(ctx)
  local recorded_at = math.max(
    tonumber((ctx or {}).price_history_latest_timestamp) or 0,
    tonumber((ctx or {}).swap_latest_timestamp) or 0,
    tonumber((ctx or {}).reference_timestamp) or 0
  )
  if recorded_at > 0 then
    return recorded_at
  end
  return fallback_epoch_ms()
end

local function snapshot_timestamp(pool, candle, ctx)
  local resolved = tonumber((candle or {}).timestamp)
    or normalize_epoch((pool or {}).last_updated_epoch)
    or normalize_epoch((pool or {}).pool_created_at_epoch)
    or 0
  if resolved > 0 then
    return resolved
  end
  return summary_recorded_at(ctx)
end

local encode_list

local function json_escape(value)
  local text = tostring(value)
  text = text:gsub("\\", "\\\\")
  text = text:gsub("\"", "\\\"")
  text = text:gsub("\b", "\\b")
  text = text:gsub("\f", "\\f")
  text = text:gsub("\n", "\\n")
  text = text:gsub("\r", "\\r")
  text = text:gsub("\t", "\\t")
  return text
end

local sorted_copy = sql_util.sorted_copy

local function latest_price_by_pool(price_history)
  local latest = {}
  for _, row in ipairs(price_history or {}) do
    local pool_address = row.pool_address
    local timestamp = normalize_epoch(row.timestamp) or 0
    local current = latest[pool_address]
    if not current or timestamp >= (current.timestamp or 0) then
      latest[pool_address] = {
        timestamp = timestamp,
        open = tonumber(row.open) or tonumber(row.open_price_usd) or tonumber(row.price_open) or nil,
        high = tonumber(row.high) or tonumber(row.high_price_usd) or tonumber(row.price_high) or nil,
        low = tonumber(row.low) or tonumber(row.low_price_usd) or tonumber(row.price_low) or nil,
        close = tonumber(row.close) or tonumber(row.close_price_usd) or tonumber(row.price_close) or nil,
        volume = tonumber(row.volume) or tonumber(row.volume_24h) or tonumber(row.trade_volume) or 0,
      }
    end
  end
  return latest
end

local function summary_by_pool(price_history_summary)
  local latest = {}
  for _, row in ipairs(price_history_summary or {}) do
    latest[row.pool_address] = {
      timestamp = tonumber(row.latest_timestamp) or 0,
      close = tonumber(row.latest_close) or nil,
      volume = tonumber(row.latest_volume) or 0,
      candle_count = tonumber(row.candle_count) or 0,
      volatility = tonumber(row.volatility) or 0,
    }
  end
  return latest
end

local function first_available(pool, ...)
  local keys = {...}
  for _, key in ipairs(keys) do
    local value = pool[key]
    if value ~= nil then
      return value
    end
  end
  return nil
end

function M.build_pool_snapshots(pools, price_history, _cfg)
  local latest = latest_price_by_pool(price_history)
  local rows = {}

  for _, pool in ipairs(sorted_copy(pools, "address")) do
    local candle = latest[pool.address] or {}
    local timestamp = snapshot_timestamp(pool, candle, _cfg)
    rows[#rows + 1] = {
      pool_address = pool.address,
      snapshot_time = timestamp,
      price_usd = candle.close or tonumber(pool.price_usd) or 0,
      volume_5m = tonumber(pool.volume_5m) or 0,
      volume_1h = tonumber(pool.volume_1h) or 0,
      volume_24h = tonumber(pool.volume_24h) or 0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0,
      txns_5m = (tonumber(pool.txns_5m_buys) or 0) + (tonumber(pool.txns_5m_sells) or 0),
      txns_1h = (tonumber(pool.txns_1h_buys) or 0) + (tonumber(pool.txns_1h_sells) or 0),
    }
  end

  return rows
end

function M.build_pool_snapshots_from_summary(pools, price_history_summary, _cfg)
  local latest = summary_by_pool(price_history_summary)
  local rows = {}

  for _, pool in ipairs(sorted_copy(pools, "address")) do
    local candle = latest[pool.address] or {}
    local timestamp = snapshot_timestamp(pool, candle, _cfg)
    rows[#rows + 1] = {
      pool_address = pool.address,
      snapshot_time = timestamp,
      price_usd = candle.close or tonumber(pool.price_usd) or 0,
      volume_5m = tonumber(pool.volume_5m) or 0,
      volume_1h = tonumber(pool.volume_1h) or 0,
      volume_24h = tonumber(pool.volume_24h) or 0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0,
      txns_5m = (tonumber(pool.txns_5m_buys) or 0) + (tonumber(pool.txns_5m_sells) or 0),
      txns_1h = (tonumber(pool.txns_1h_buys) or 0) + (tonumber(pool.txns_1h_sells) or 0),
    }
  end

  return rows
end

local function max_epoch_from_rows(rows, field)
  local max_value = 0
  for _, row in ipairs(rows or {}) do
    local value = normalize_epoch(row[field]) or 0
    if value > max_value then
      max_value = value
    end
  end
  return max_value
end

local function dex_list(pools)
  local seen = {}
  local out = {}
  for _, pool in ipairs(pools or {}) do
    local dex = pool.dex or pool.dex_id or "unknown"
    if not seen[dex] then
      seen[dex] = true
      out[#out + 1] = dex
    end
  end
  table.sort(out)
  return out
end

function M.build_performance_metrics(ctx)
  ctx = ctx or {}
  local tokens = ctx.tokens or {}
  local pools = ctx.pools or {}
  local swaps = ctx.swaps or ctx.swap_transactions or {}
  local price_history = ctx.price_history or {}
  local recorded_at = math.max(
    max_epoch_from_rows(price_history, "timestamp"),
    max_epoch_from_rows(swaps, "timestamp")
  )
  local total_liquidity = 0
  for _, pool in ipairs(pools) do
    total_liquidity = total_liquidity + (tonumber(pool.liquidity_usd) or 0)
  end

  local rows = {
    {metric_type = "token_count", value = #tokens, recorded_at = recorded_at},
    {metric_type = "pool_count", value = #pools, recorded_at = recorded_at},
    {metric_type = "swap_count", value = #swaps, recorded_at = recorded_at},
    {metric_type = "price_history_count", value = #price_history, recorded_at = recorded_at},
    {metric_type = "avg_liquidity_usd", value = #pools > 0 and (total_liquidity / #pools) or 0, recorded_at = recorded_at},
    {metric_type = "dex_count", value = #dex_list(pools), recorded_at = recorded_at},
  }

  return rows
end

function M.build_performance_metrics_from_summary(ctx)
  ctx = ctx or {}
  local tokens = ctx.tokens or {}
  local pools = ctx.pools or {}
  local recorded_at = summary_recorded_at(ctx)
  local total_liquidity = 0
  for _, pool in ipairs(pools) do
    total_liquidity = total_liquidity + (tonumber(pool.liquidity_usd) or 0)
  end

  local rows = {
    {metric_type = "token_count", value = #tokens, recorded_at = recorded_at},
    {metric_type = "pool_count", value = #pools, recorded_at = recorded_at},
    {metric_type = "swap_count", value = tonumber(ctx.swap_count) or 0, recorded_at = recorded_at},
    {metric_type = "price_history_count", value = tonumber(ctx.price_history_count) or 0, recorded_at = recorded_at},
    {metric_type = "avg_liquidity_usd", value = #pools > 0 and (total_liquidity / #pools) or 0, recorded_at = recorded_at},
    {metric_type = "dex_count", value = #dex_list(pools), recorded_at = recorded_at},
  }

  return rows
end

local function token_lookup(tokens)
  local out = {}
  for _, token in ipairs(tokens or {}) do
    out[token.address] = token
  end
  return out
end

local function pool_sort_value(pool)
  return tonumber(pool.liquidity_usd) or 0
end

function M.build_event_templates(ctx)
  ctx = ctx or {}
  local pools = sorted_copy(ctx.pools or {}, "address")
  table.sort(pools, function(left, right)
    return pool_sort_value(left) > pool_sort_value(right)
  end)

  local tokens = token_lookup(ctx.tokens or {})
  local swaps = ctx.swaps or ctx.swap_transactions or {}
  local latest_at = math.max(
    max_epoch_from_rows(ctx.price_history or {}, "timestamp"),
    max_epoch_from_rows(swaps, "timestamp")
  )
  local rows = {}

  local template_specs = {
    {event_type = "swap", label = "Swap alert"},
    {event_type = "whale", label = "Whale alert"},
    {event_type = "liquidity_add", label = "Liquidity add"},
    {event_type = "new_pool", label = "New listing"},
  }

  for index, spec in ipairs(template_specs) do
    local pool = pools[((index - 1) % math.max(1, #pools)) + 1]
    local token = pool and tokens[pool.token_base_address] or nil
    local wallet = nil
    local tx_hash = synthetic_identity.transaction_signature(
      "template",
      string.format("%s:%s:%d", spec.event_type, pool and pool.address or "global", index)
    )
    for _, swap in ipairs(swaps) do
      if not pool or swap.pool_address == pool.address then
        wallet = swap.trader_wallet
        tx_hash = swap.signature or tx_hash
        break
      end
    end

    rows[#rows + 1] = {
      event_type = spec.event_type,
      token_symbol = pool and pool.token_base_symbol or (token and token.symbol) or "UNKNOWN",
      token_logo_url = token and token.logo_url or nil,
      description_template = string.format(
        "%s for %s on %s",
        spec.label,
        pool and (pool.token_base_symbol or "pair") or "the market",
        pool and (pool.dex or "unknown") or "the market"
      ),
      wallet_address = wallet,
      amount_usd = pool and tonumber(pool.volume_24h) or 0,
      dex_name = pool and pool.dex or "unknown",
      tx_hash = tx_hash,
      collected_at = latest_at,
    }
  end

  return rows
end

local function swap_sample_lookup(samples)
  local out = {}
  for _, sample in ipairs(samples or {}) do
    out[sample.pool_address] = sample
  end
  return out
end

function M.build_event_templates_from_summary(ctx)
  ctx = ctx or {}
  local pools = sorted_copy(ctx.pools or {}, "address")
  table.sort(pools, function(left, right)
    return pool_sort_value(left) > pool_sort_value(right)
  end)

  local tokens = token_lookup(ctx.tokens or {})
  local latest_at = summary_recorded_at(ctx)
  local sample_by_pool = swap_sample_lookup(ctx.swap_template_samples)
  local rows = {}

  local template_specs = {
    {event_type = "swap", label = "Swap alert"},
    {event_type = "whale", label = "Whale alert"},
    {event_type = "liquidity_add", label = "Liquidity add"},
    {event_type = "new_pool", label = "New listing"},
  }

  for index, spec in ipairs(template_specs) do
    local pool = pools[((index - 1) % math.max(1, #pools)) + 1]
    local token = pool and tokens[pool.token_base_address] or nil
    local sample = pool and sample_by_pool[pool.address] or nil
    local tx_hash = sample and sample.signature or synthetic_identity.transaction_signature(
      "template",
      string.format("%s:%s:%d", spec.event_type, pool and pool.address or "global", index)
    )

    rows[#rows + 1] = {
      event_type = spec.event_type,
      token_symbol = pool and pool.token_base_symbol or (token and token.symbol) or "UNKNOWN",
      token_logo_url = token and token.logo_url or nil,
      description_template = string.format(
        "%s for %s on %s",
        spec.label,
        pool and (pool.token_base_symbol or "pair") or "the market",
        pool and (pool.dex or "unknown") or "the market"
      ),
      wallet_address = sample and sample.trader_wallet or nil,
      amount_usd = pool and tonumber(pool.volume_24h) or 0,
      dex_name = pool and pool.dex or "unknown",
      tx_hash = tx_hash,
      collected_at = latest_at,
    }
  end

  return rows
end

function M.build_api_cache(ctx)
  ctx = ctx or {}
  local tokens = ctx.tokens or {}
  local pools = ctx.pools or {}
  local price_history = ctx.price_history or {}
  local swaps = ctx.swaps or ctx.swap_transactions or {}
  local latest_at = math.max(
    max_epoch_from_rows(price_history, "timestamp"),
    max_epoch_from_rows(swaps, "timestamp")
  )
  local ttl_ms = (tonumber(ctx.cache_ttl_seconds) or 86400) * 1000

  local token_symbols = {}
  for _, token in ipairs(tokens) do
    token_symbols[#token_symbols + 1] = token.symbol
  end
  table.sort(token_symbols)

  local dex_names = dex_list(pools)
  local rows = {
    {
      cache_key = "seed:tokens",
      value = string.format('{"count":%d,"symbols":%s}', #tokens, encode_list(token_symbols)),
      expires_at = latest_at + ttl_ms,
    },
    {
      cache_key = "seed:pools",
      value = string.format('{"count":%d,"dexes":%s}', #pools, encode_list(dex_names)),
      expires_at = latest_at + ttl_ms,
    },
    {
      cache_key = "seed:history",
      value = string.format('{"price_history":%d,"swaps":%d}', #price_history, #swaps),
      expires_at = latest_at + ttl_ms,
    },
  }

  return rows
end

function M.build_api_cache_from_summary(ctx)
  ctx = ctx or {}
  local tokens = ctx.tokens or {}
  local pools = ctx.pools or {}
  local latest_at = summary_recorded_at(ctx)
  local ttl_ms = (tonumber(ctx.cache_ttl_seconds) or 86400) * 1000

  local token_symbols = {}
  for _, token in ipairs(tokens) do
    token_symbols[#token_symbols + 1] = token.symbol
  end
  table.sort(token_symbols)

  local dex_names = dex_list(pools)
  local rows = {
    {
      cache_key = "seed:tokens",
      value = string.format('{"count":%d,"symbols":%s}', #tokens, encode_list(token_symbols)),
      expires_at = latest_at + ttl_ms,
    },
    {
      cache_key = "seed:pools",
      value = string.format('{"count":%d,"dexes":%s}', #pools, encode_list(dex_names)),
      expires_at = latest_at + ttl_ms,
    },
    {
      cache_key = "seed:history",
      value = string.format(
        '{"price_history":%d,"swaps":%d}',
        tonumber(ctx.price_history_count) or 0,
        tonumber(ctx.swap_count) or 0
      ),
      expires_at = latest_at + ttl_ms,
    },
  }

  return rows
end

function M._to_sql_timestamp(value)
  return epoch_to_datetime(value)
end

function M._sql_quote(value)
  return sql_quote(value)
end

encode_list = function(values)
  local out = {}
  for index, value in ipairs(values or {}) do
    out[index] = '"' .. json_escape(value) .. '"'
  end
  return "[" .. table.concat(out, ",") .. "]"
end

local function insert_rows(con, table_name, columns, rows, timestamp_columns)
  if #rows == 0 then
    return 0
  end

  local batches = {}
  for _, row in ipairs(rows) do
    local values = {}
    for _, column in ipairs(columns) do
      local value = row[column]
      if timestamp_columns and timestamp_columns[column] then
        value = epoch_to_datetime(value)
      end
      values[#values + 1] = sql_value(value)
    end
    batches[#batches + 1] = "(" .. table.concat(values, ", ") .. ")"
  end

  con:query(
    string.format(
      "INSERT INTO %s (%s) VALUES %s",
      table_name,
      table.concat(columns, ", "),
      table.concat(batches, ",")
    )
  )

  return #rows
end

function M.seed(con, ctx)
  ctx = ctx or {}
  local pool_snapshots
  local performance_metrics
  local event_templates
  local api_cache
  local price_history_count
  local swap_count

  if ctx.price_history_summary or ctx.swap_count ~= nil then
    pool_snapshots = M.build_pool_snapshots_from_summary(ctx.pools or {}, ctx.price_history_summary or {}, ctx)
    performance_metrics = M.build_performance_metrics_from_summary(ctx)
    event_templates = M.build_event_templates_from_summary(ctx)
    api_cache = M.build_api_cache_from_summary(ctx)
    price_history_count = tonumber(ctx.price_history_count) or 0
    swap_count = tonumber(ctx.swap_count) or 0
  else
    local pools = ctx.pools or {}
    local price_history = ctx.price_history or {}
    local swaps = ctx.swaps or ctx.swap_transactions or {}

    pool_snapshots = M.build_pool_snapshots(pools, price_history, ctx)
    performance_metrics = M.build_performance_metrics(ctx)
    event_templates = M.build_event_templates(ctx)
    api_cache = M.build_api_cache(ctx)
    price_history_count = #price_history
    swap_count = #swaps
  end

  con:query("DELETE FROM pool_snapshots")
  con:query("DELETE FROM performance_metrics")
  con:query("DELETE FROM event_templates")
  con:query("DELETE FROM api_cache")

  local snapshot_count = insert_rows(
    con,
    "pool_snapshots",
    {"pool_address", "snapshot_time", "price_usd", "volume_5m", "volume_1h", "volume_24h", "liquidity_usd", "txns_5m", "txns_1h"},
    pool_snapshots,
    {snapshot_time = true}
  )
  local metric_count = insert_rows(
    con,
    "performance_metrics",
    {"metric_type", "value", "recorded_at"},
    performance_metrics,
    {recorded_at = true}
  )
  local template_count = insert_rows(
    con,
    "event_templates",
    {"event_type", "token_symbol", "token_logo_url", "description_template", "wallet_address", "amount_usd", "dex_name", "tx_hash", "collected_at"},
    event_templates,
    {collected_at = true}
  )
  local cache_count = insert_rows(
    con,
    "api_cache",
    {"cache_key", "value", "expires_at"},
    api_cache
  )

  return {
    pool_snapshots = snapshot_count,
    performance_metrics = metric_count,
    event_templates = template_count,
    api_cache = cache_count,
    price_history = price_history_count,
    swap_transactions = swap_count,
  }
end

return M
