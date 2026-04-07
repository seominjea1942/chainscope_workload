local sql_util = require("sql_util")

local M = {}
local epoch = require("epoch")
local sql_value = sql_util.value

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

local function pair_name(row)
  return string.format("%s/%s", row.token_base_symbol or "BASE", row.token_quote_symbol or "QUOTE")
end

local function short_wallet(address)
  local text = tostring(address or "unknown")
  if #text <= 10 then
    return text
  end
  return text:sub(1, 4) .. "..." .. text:sub(-4)
end

local function format_usd(value)
  return string.format("$%.2f", tonumber(value) or 0)
end

local function copy_and_sort(rows, comparator)
  local out = {}
  for index, row in ipairs(rows or {}) do
    out[index] = row
  end
  table.sort(out, comparator)
  return out
end

local function filter_rows(rows, predicate)
  local out = {}
  for _, row in ipairs(rows or {}) do
    if predicate(row) then
      out[#out + 1] = row
    end
  end
  return out
end

local function compute_event_quotas(event_count)
  local weights = {
    {event_type = "swap", weight = 0.42},
    {event_type = "large_trade", weight = 0.18},
    {event_type = "smart_money", weight = 0.10},
    {event_type = "whale", weight = 0.08},
    {event_type = "new_pool", weight = 0.04},
    {event_type = "liquidity_add", weight = 0.09},
    {event_type = "liquidity_remove", weight = 0.09},
  }

  local quotas = {}
  local remainders = {}
  local allocated = 0

  for index, item in ipairs(weights) do
    local exact = event_count * item.weight
    local base = math.floor(exact)
    quotas[item.event_type] = base
    allocated = allocated + base
    remainders[index] = {
      event_type = item.event_type,
      remainder = exact - base,
    }
  end

  table.sort(remainders, function(left, right)
    return left.remainder > right.remainder
  end)

  local remaining = math.max(0, event_count - allocated)
  for index = 1, remaining do
    local target = remainders[((index - 1) % #remainders) + 1]
    quotas[target.event_type] = quotas[target.event_type] + 1
  end

  return quotas
end

local function build_swap_description(event_type, row, ordinal)
  local pair = pair_name(row)
  local amount = format_usd(row.usd_value)
  local wallet = short_wallet(row.trader_wallet)
  local side = tostring(row.side or "swap")
  local templates = {
    swap = {
      "Swap flow on %s via %s: %s wallet rotated %s for %s.",
      "Trading pulse on %s at %s: %s side %s for %s.",
      "Orderflow update for %s on %s: %s wallet printed a %s around %s.",
    },
    large_trade = {
      "Large %s on %s via %s from %s for %s.",
      "Block-sized %s crossed %s on %s: %s moved %s.",
      "Heavy %s interest on %s (%s) with %s notional from %s.",
    },
    whale = {
      "Whale alert: %s wallet hit %s on %s for %s.",
      "Whale-sized %s through %s on %s from %s worth %s.",
      "Big-wallet move on %s via %s: %s pushed %s for %s.",
    },
    smart_money = {
      "Smart money tracked on %s via %s: %s executed %s for %s.",
      "Signal wallet %s rotated through %s on %s for %s.",
      "Smart flow on %s (%s): %s wallet placed a %s near %s.",
    },
  }
  local choices = templates[event_type] or templates.swap
  local template = choices[((ordinal - 1) % #choices) + 1]
  return string.format(template, side, pair, row.dex or "unknown", wallet, amount)
end

local function build_pool_description(event_type, row, ordinal)
  local pair = pair_name(row)
  local dex = row.dex or "unknown"
  local liquidity = tonumber(row.liquidity_usd) or 0
  local delta = liquidity * (0.03 + (((ordinal - 1) % 7) * 0.01))

  if event_type == "new_pool" then
    local templates = {
      "New pool watch: %s launched on %s with starting liquidity near %s.",
      "Fresh listing detected on %s: %s opened with roughly %s in liquidity.",
      "New pool momentum for %s via %s, opening around %s of liquidity.",
    }
    local template = templates[((ordinal - 1) % #templates) + 1]
    return string.format(template, pair, dex, format_usd(liquidity))
  end

  if event_type == "liquidity_add" then
    local templates = {
      "Liquidity add on %s via %s, depth expanded by about %s.",
      "Pool depth increased on %s (%s) with roughly %s added.",
      "Fresh liquidity arrived for %s on %s, adding close to %s.",
    }
    local template = templates[((ordinal - 1) % #templates) + 1]
    return string.format(template, pair, dex, format_usd(delta))
  end

  local templates = {
    "Liquidity trimmed on %s via %s, about %s pulled from the pool.",
    "Pool depth softened on %s (%s) with roughly %s removed.",
    "Liquidity rotation on %s at %s withdrew close to %s.",
  }
  local template = templates[((ordinal - 1) % #templates) + 1]
  return string.format(template, pair, dex, format_usd(delta))
end

local function flush_event_batch(con, batch)
  if #batch == 0 then
    return
  end

  con:query(
    "INSERT INTO defi_events " ..
      "(event_type, severity, description, timestamp, pool_address, dex, trader_wallet, usd_value, created_at) VALUES " ..
      table.concat(batch, ",")
  )
end

function M.seed_wallet_profiles(con, cfg)
  con:query("DELETE FROM wallet_profiles")

  con:query(string.format([[
    REPLACE INTO wallet_profiles
      (address, label, total_volume, trade_count, buy_count, sell_count,
       pools_traded, avg_trade_size, first_seen, last_seen)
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
    REPLACE INTO pool_stats_live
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
      WHERE st.timestamp >= COALESCE(
        (SELECT MAX(timestamp) FROM swap_transactions),
        0
      ) - 86400000
      GROUP BY st.pool_address
    ) agg
      ON agg.pool_address = p.address
  ]])

  return con:query_row("SELECT COUNT(*) FROM pool_stats_live")
end

function M.seed_events(con, cfg)
  local event_count = tonumber(cfg.event_count) or 0
  con:query("DELETE FROM defi_events")
  if event_count <= 0 then
    return 0
  end

  local swap_limit = math.min(math.max(event_count, (cfg.pool_count or 0) * 24, 5000), 50000)
  local pool_limit = math.min(math.max((cfg.pool_count or 0) * 4, 500), 5000)

  local swaps = fetch_rows(
    con,
    string.format([[
      SELECT
        st.timestamp,
        st.pool_address,
        st.dex,
        st.trader_wallet,
        st.usd_value,
        st.side,
        wp.label,
        p.token_base_symbol,
        p.token_quote_symbol,
        p.liquidity_usd
      FROM swap_transactions st
      LEFT JOIN wallet_profiles wp ON wp.address = st.trader_wallet
      LEFT JOIN pools p ON p.address = st.pool_address
      ORDER BY st.timestamp DESC
      LIMIT %d
    ]], swap_limit),
    {
      "timestamp",
      "pool_address",
      "dex",
      "trader_wallet",
      "usd_value",
      "side",
      "label",
      "token_base_symbol",
      "token_quote_symbol",
      "liquidity_usd",
    },
    {
      timestamp = true,
      usd_value = true,
      liquidity_usd = true,
    }
  )

  local pools = fetch_rows(
    con,
    string.format([[
      SELECT
        address,
        dex,
        token_base_symbol,
        token_quote_symbol,
        liquidity_usd,
        volume_24h,
        COALESCE(]] .. epoch.sql_unix_ms("pool_created_at") .. [[, ]] .. epoch.sql_unix_ms("UTC_TIMESTAMP()") .. [[) AS pool_created_ts
      FROM pools
      ORDER BY pool_created_at DESC, address ASC
      LIMIT %d
    ]], pool_limit),
    {
      "address",
      "dex",
      "token_base_symbol",
      "token_quote_symbol",
      "liquidity_usd",
      "volume_24h",
      "pool_created_ts",
    },
    {
      liquidity_usd = true,
      volume_24h = true,
      pool_created_ts = true,
    }
  )

  local latest_swap_ts = 0
  for _, row in ipairs(swaps) do
    latest_swap_ts = math.max(latest_swap_ts, epoch.normalize_epoch_ms(row.timestamp) or 0)
  end

  local ordinary_swaps = swaps
  local large_trade_swaps = filter_rows(swaps, function(row)
    return (tonumber(row.usd_value) or 0) >= 500
  end)
  local whale_swaps = filter_rows(swaps, function(row)
    return (tonumber(row.usd_value) or 0) >= 2000
  end)
  if #whale_swaps == 0 then
    whale_swaps = copy_and_sort(swaps, function(left, right)
      return (tonumber(left.usd_value) or 0) > (tonumber(right.usd_value) or 0)
    end)
  end
  local smart_money_swaps = filter_rows(swaps, function(row)
    return row.label == "smart_money"
  end)
  if #smart_money_swaps == 0 then
    smart_money_swaps = filter_rows(swaps, function(row)
      local amount = tonumber(row.usd_value) or 0
      return amount >= 500 and amount < 5000 and row.label ~= "whale"
    end)
  end
  if #smart_money_swaps == 0 then
    smart_money_swaps = ordinary_swaps
  end

  local quotas = compute_event_quotas(event_count)
  local category_order = {
    "swap",
    "large_trade",
    "smart_money",
    "whale",
    "new_pool",
    "liquidity_add",
    "liquidity_remove",
  }
  local category_candidates = {
    swap = ordinary_swaps,
    large_trade = large_trade_swaps,
    smart_money = smart_money_swaps,
    whale = whale_swaps,
    new_pool = pools,
    liquidity_add = pools,
    liquidity_remove = pools,
  }
  local indexes = {}
  local ordinals = {}
  local events = {}
  local batch = {}
  local recent_keys = {}
  local recent_window = {}
  local pool_counts = {}
  local max_pool_events = math.max(12, math.ceil(event_count / math.max(1, math.min(#pools, 200))) * 4)

  local function remember_key(key)
    recent_window[#recent_window + 1] = key
    recent_keys[key] = (recent_keys[key] or 0) + 1
    if #recent_window > 200 then
      local expired = table.remove(recent_window, 1)
      local remaining = (recent_keys[expired] or 1) - 1
      if remaining <= 0 then
        recent_keys[expired] = nil
      else
        recent_keys[expired] = remaining
      end
    end
  end

  local function next_candidate(category)
    local candidates = category_candidates[category] or {}
    if #candidates == 0 then
      return nil
    end
    indexes[category] = ((indexes[category] or 0) % #candidates) + 1
    ordinals[category] = (ordinals[category] or 0) + 1
    return candidates[indexes[category]], ordinals[category]
  end

  local function build_event(category, row, ordinal, sequence)
    if category == "new_pool" or category == "liquidity_add" or category == "liquidity_remove" then
      local severity = category == "new_pool" and "medium" or "low"
      local base_ts = math.max(latest_swap_ts - (sequence * 250), epoch.normalize_epoch_ms(row.pool_created_ts) or 0)
      return {
        event_type = category,
        severity = severity,
        description = build_pool_description(category, row, ordinal),
        timestamp = math.floor(base_ts),
        pool_address = row.address,
        dex = row.dex,
        trader_wallet = nil,
        usd_value = tonumber(row.liquidity_usd) or 0,
      }
    end

    local amount = tonumber(row.usd_value) or 0
    local severity = "low"
    if category == "whale" then
      severity = "high"
    elseif category == "large_trade" or category == "smart_money" or amount >= 1500 then
      severity = "medium"
    end

    return {
      event_type = category,
      severity = severity,
      description = build_swap_description(category, row, ordinal),
      timestamp = (epoch.normalize_epoch_ms(row.timestamp) or 0) + ((sequence - 1) % 997),
      pool_address = row.pool_address,
      dex = row.dex,
      trader_wallet = row.trader_wallet,
      usd_value = amount,
    }
  end

  local function push_event(event, options)
    options = options or {}
    if not event or #events >= event_count then
      return false
    end

    local pool_address = tostring(event.pool_address or "")
    if not options.ignore_pool_cap and pool_address ~= "" and (pool_counts[pool_address] or 0) >= max_pool_events then
      return false
    end

    local dedupe_key = table.concat({
      event.event_type or "",
      pool_address,
      tostring(event.trader_wallet or ""),
      event.description or "",
    }, "|")
    local recent_limit = tonumber(options.recent_limit) or 3
    if not options.ignore_recent and (recent_keys[dedupe_key] or 0) >= recent_limit then
      return false
    end

    events[#events + 1] = event
    pool_counts[pool_address] = (pool_counts[pool_address] or 0) + 1
    remember_key(dedupe_key)

    batch[#batch + 1] = string.format(
      "(%s,%s,%s,%s,%s,%s,%s,%s,UTC_TIMESTAMP())",
      sql_value(event.event_type),
      sql_value(event.severity),
      sql_value(event.description),
      sql_value(event.timestamp),
      sql_value(event.pool_address),
      sql_value(event.dex),
      sql_value(event.trader_wallet),
      sql_value(event.usd_value)
    )
    if #batch >= 500 then
      flush_event_batch(con, batch)
      batch = {}
    end
    return true
  end

  local sequence = 0
  local stalled_rounds = 0
  while #events < event_count do
    local progressed = false

    for _, category in ipairs(category_order) do
      if quotas[category] > 0 and #events < event_count then
        local candidate, ordinal = next_candidate(category)
        if candidate then
          sequence = sequence + 1
          if push_event(build_event(category, candidate, ordinal, sequence)) then
            quotas[category] = quotas[category] - 1
            progressed = true
          end
        end
      end
    end

    if not progressed then
      stalled_rounds = stalled_rounds + 1
      local forced = false
      for attempt = 1, 512 do
        local category = category_order[((stalled_rounds + attempt - 1) % #category_order) + 1]
        local fallback, ordinal = next_candidate(category)
        if fallback then
          sequence = sequence + 1
          local ignore_recent = stalled_rounds >= 2 or attempt > 32
          local ignore_pool_cap = stalled_rounds >= 4
          local recent_limit = ignore_recent and 6 or 3
          if push_event(build_event(category, fallback, ordinal + stalled_rounds, sequence), {
            ignore_recent = ignore_recent,
            ignore_pool_cap = ignore_pool_cap,
            recent_limit = recent_limit,
          }) then
            forced = true
            break
          end
        end
      end
      if not forced then
        break
      end
    else
      stalled_rounds = 0
    end
  end

  flush_event_batch(con, batch)

  return #events
end

function M.refresh_live_tables(con, cfg)
  local wallet_profiles = M.seed_wallet_profiles(con, cfg)
  local pool_stats = M.seed_pool_stats(con)
  local events = M.seed_events(con, cfg)
  return wallet_profiles, pool_stats, events
end

return M
