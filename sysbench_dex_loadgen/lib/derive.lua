local sql_util = require("sql_util")

local M = {}
local epoch = require("epoch")
local sql_value = sql_util.value
local sql_quote = sql_util.quote
local BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
local WALLET_PROFILE_BUCKET_PREFIX_LENGTH = 2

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

local function trim_trailing_zeroes(text)
  local out = tostring(text or "")
  out = out:gsub("(%..-)0+$", "%1")
  out = out:gsub("%.0+$", "")
  out = out:gsub("%.$", "")
  return out
end

local function format_compact_number(value)
  local numeric = tonumber(value) or 0
  local abs_value = math.abs(numeric)
  local suffix = ""
  local divisor = 1

  if abs_value >= 1000000000 then
    suffix = "B"
    divisor = 1000000000
  elseif abs_value >= 1000000 then
    suffix = "M"
    divisor = 1000000
  elseif abs_value >= 1000 then
    suffix = "K"
    divisor = 1000
  end

  local scaled = numeric / divisor
  local precision = 0
  if divisor > 1 and math.abs(scaled) < 100 then
    precision = 1
  elseif divisor == 1 and math.abs(scaled) < 100 then
    precision = 1
  end

  return trim_trailing_zeroes(string.format("%." .. tostring(precision) .. "f", scaled)) .. suffix
end

local function format_compact_usd(value)
  return "$" .. format_compact_number(value)
end

local function normalize_trade_side(side)
  local text = tostring(side or ""):lower()
  if text == "buy" or text == "sell" then
    return text
  end
  return "swap"
end

local function trade_verb(side)
  local normalized = normalize_trade_side(side)
  if normalized == "buy" then
    return "bought"
  end
  if normalized == "sell" then
    return "sold"
  end
  return "swapped"
end

local function swap_subject(event_type)
  if event_type == "whale" then
    return "whale"
  end
  if event_type == "smart_money" then
    return "smart money"
  end
  if event_type == "large_trade" then
    return "large trader"
  end
  return nil
end

local function trade_token_symbol(row)
  return row.token_base_symbol or row.token_quote_symbol or "token"
end

local function estimate_trade_token_amount(row)
  local usd_value = tonumber((row or {}).usd_value) or 0
  local price_usd = tonumber((row or {}).price_usd) or 0
  if price_usd <= 0 then
    return nil
  end
  return usd_value / price_usd
end

local function is_smart_money_trade(row)
  local amount = tonumber((row or {}).usd_value) or 0
  return tostring((row or {}).label or "") == "smart_money"
    and normalize_trade_side((row or {}).side) == "buy"
    and amount >= 5000
end

local function is_whale_trade(row)
  local amount = tonumber((row or {}).usd_value) or 0
  return amount >= 10000 and not is_smart_money_trade(row)
end

local function is_large_trade(row)
  local amount = tonumber((row or {}).usd_value) or 0
  return amount >= 2000 and not is_smart_money_trade(row) and not is_whale_trade(row)
end

local function classify_swap_event(row)
  if is_smart_money_trade(row) then
    return "smart_money", "medium"
  end
  if is_whale_trade(row) then
    return "whale", "high"
  end
  if is_large_trade(row) then
    return "large_trade", "medium"
  end
  return "swap", "low"
end

local function copy_and_sort(rows, comparator)
  local out = {}
  for index, row in ipairs(rows or {}) do
    out[index] = row
  end
  table.sort(out, comparator)
  return out
end

local function wallet_profile_run_id(cfg)
  if cfg and cfg.run_id and cfg.run_id ~= "" then
    return tostring(cfg.run_id)
  end
  return string.format("%s-materialize", tostring((cfg or {}).profile or "run"))
end

local function wallet_profile_bucket_prefixes(prefix_length)
  local prefixes = { "" }

  for _ = 1, math.max(1, tonumber(prefix_length) or WALLET_PROFILE_BUCKET_PREFIX_LENGTH) do
    local next_prefixes = {}
    for _, prefix in ipairs(prefixes) do
      for alphabet_index = 1, #BASE58_ALPHABET do
        next_prefixes[#next_prefixes + 1] =
          prefix .. BASE58_ALPHABET:sub(alphabet_index, alphabet_index)
      end
    end
    prefixes = next_prefixes
  end

  return prefixes
end

local function wallet_profile_bucket_checkpoint_count(con, cfg)
  return tonumber(con:query_row(string.format(
    "SELECT COUNT(*) FROM prepare_wallet_profile_bucket_checkpoints WHERE run_id = %s",
    sql_quote(wallet_profile_run_id(cfg))
  ))) or 0
end

local function wallet_profile_stage_row_count(con)
  return tonumber(con:query_row("SELECT COUNT(*) FROM prepare_wallet_profile_stage")) or 0
end

local function clear_wallet_profile_bucket_checkpoints(con, cfg)
  con:query(string.format(
    "DELETE FROM prepare_wallet_profile_bucket_checkpoints WHERE run_id = %s",
    sql_quote(wallet_profile_run_id(cfg))
  ))
end

local function load_completed_wallet_profile_buckets(con, cfg)
  local completed = {}
  local result = con:query(string.format([[
    SELECT prefix, status
    FROM prepare_wallet_profile_bucket_checkpoints
    WHERE run_id = %s
  ]], sql_quote(wallet_profile_run_id(cfg))))
  if not result then
    return completed
  end

  if result.nrows ~= nil then
    for _ = 1, tonumber(result.nrows) or 0 do
      local row = result:fetch_row()
      if not row then
        break
      end
      if tostring(row[2] or "") == "completed" then
        completed[tostring(row[1] or "")] = true
      end
    end
    return completed
  end

  while true do
    local row = result:fetch_row()
    if not row then
      break
    end
    if tostring(row[2] or "") == "completed" then
      completed[tostring(row[1] or "")] = true
    end
  end

  return completed
end

local function save_wallet_profile_bucket_checkpoint(con, cfg, prefix, status)
  con:query(string.format([[
    REPLACE INTO prepare_wallet_profile_bucket_checkpoints (run_id, prefix, status)
    VALUES (%s, %s, %s)
  ]],
    sql_quote(wallet_profile_run_id(cfg)),
    sql_quote(tostring(prefix or "")),
    sql_quote(tostring(status or "completed"))
  ))
end

local function seed_wallet_profile_stage_prefix(con, prefix)
  local like_pattern = sql_quote(tostring(prefix or "") .. "%")
  local sql = string.format([[
    REPLACE INTO prepare_wallet_profile_stage
      (address, total_volume, trade_count, buy_count, sell_count,
       pools_traded, avg_trade_size, first_seen, last_seen)
    SELECT /*+ STREAM_AGG() */
      st.trader_wallet AS address,
      ROUND(SUM(st.usd_value), 2) AS total_volume,
      COUNT(*) AS trade_count,
      SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END) AS buy_count,
      SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count,
      COUNT(DISTINCT st.pool_address) AS pools_traded,
      ROUND(AVG(st.usd_value), 2) AS avg_trade_size,
      MIN(st.timestamp) AS first_seen,
      MAX(st.timestamp) AS last_seen
    FROM swap_transactions st USE INDEX (idx_trader)
    WHERE st.trader_wallet IS NOT NULL
      AND st.trader_wallet <> ''
      AND st.trader_wallet LIKE %s
    GROUP BY st.trader_wallet
  ]], like_pattern)

  con:query(sql)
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
  local actor = swap_subject(event_type)
  local verb = trade_verb((row or {}).side)
  local dex = row.dex or "unknown"
  local usd_amount = format_compact_usd((row or {}).usd_value)
  local token_symbol = trade_token_symbol(row)
  local token_amount = estimate_trade_token_amount(row)
  local token_phrase

  if token_amount and token_amount > 0 then
    token_phrase = string.format("%s %s", format_compact_number(token_amount), token_symbol)
  else
    token_phrase = pair_name(row)
  end

  if actor then
    return string.format("%s %s %s %s via %s", actor, verb, token_phrase, usd_amount, dex)
  end

  return string.format("%s %s %s via %s", verb, token_phrase, usd_amount, dex)
end

local function build_pool_description(event_type, row, ordinal)
  local pair = pair_name(row)
  local dex = row.dex or "unknown"
  local liquidity = tonumber(row.liquidity_usd) or 0
  local delta = liquidity * (0.03 + (((ordinal - 1) % 7) * 0.01))

  if event_type == "new_pool" then
    local templates = {
      "New pool: %s launched on %s with about %s liquidity.",
      "Fresh listing on %s: %s opened near %s liquidity.",
      "%s went live on %s with roughly %s liquidity.",
    }
    local template = templates[((ordinal - 1) % #templates) + 1]
    return string.format(template, pair, dex, format_usd(liquidity))
  end

  if event_type == "liquidity_add" then
    local templates = {
      "Liquidity add on %s via %s, about %s added.",
      "Depth increased on %s at %s by roughly %s.",
      "Pool liquidity rose on %s via %s, near %s added.",
    }
    local template = templates[((ordinal - 1) % #templates) + 1]
    return string.format(template, pair, dex, format_usd(delta))
  end

  local templates = {
    "Liquidity removal on %s via %s, about %s withdrawn.",
    "Depth pulled from %s at %s, roughly %s removed.",
    "Pool liquidity fell on %s via %s, near %s withdrawn.",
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

local function shard_predicate_sql(expression, shard_index, shard_count)
  local normalized_count = math.max(1, tonumber(shard_count) or 1)
  if normalized_count <= 1 then
    return nil
  end
  local normalized_index = (math.max(0, tonumber(shard_index) or 0)) % normalized_count
  return string.format("MOD(CRC32(%s), %d) = %d", expression, normalized_count, normalized_index)
end

local function build_pool_stats_upsert_sql(shard_index, shard_count)
  -- Shard filter moved from swap_transactions to pools.
  -- Previously: shard predicate MOD(CRC32(st.pool_address), N) = M inside the
  -- aggregate subquery forced a full IndexRangeScan on idx_timestamp over
  -- the 24h window (~28.5M rows for the current dataset), then discarded 90%
  -- in a cop[tikv] Selection -- the post-scan CRC32 filter was the dominant
  -- cost (Selection took ~1m14s in prod EXPLAIN ANALYZE).
  --
  -- Now: resolve shard on pools first (~12.9K rows of 129K per shard),
  -- then INL_JOIN each pool to swap_transactions via idx_pool_time
  -- (pool_address, timestamp) as a per-pool range seek. Same 24h window,
  -- but swap_transactions actRows drops to ~2.9M (~10x less) and the
  -- query completes in ~5.5s vs ~27s.
  --
  -- COUNT(*) -> COUNT(st.signature) so LEFT JOIN misses (pools with no
  -- swap in window) count as 0 rather than 1. SUM(CASE ...)/ROUND() folded
  -- into the final projection since the inner subquery is gone.
  local pool_predicate = shard_predicate_sql("p.address", shard_index, shard_count)
  local pool_where = ""

  if pool_predicate then
    pool_where = "\n  WHERE " .. pool_predicate
  end

  -- MEMORY_QUOTA(4096 MB): raises per-query memory limit from the 1 GiB
  -- default. Production had whale pools (10k+ unique traders per pool)
  -- in the 24h window, which pushed HashAgg's per-group DISTINCT state
  -- + IndexJoin materialisation past the default 1 GiB ceiling roughly
  -- every ~3 min, crashing the loadgen chunk with errno 8175. Measured
  -- peak working set ~900 MiB on bench data, with variance across shards
  -- and data growth. 4 GiB gives ~4x headroom and keeps the query under
  -- TiDB server memory limits.
  return [[
  REPLACE INTO pool_stats_live
    (pool_address, txn_count_24h, unique_traders_24h, buy_count_24h, sell_count_24h, buy_sell_ratio, updated_at)
  SELECT /*+ INL_JOIN(st), MEMORY_QUOTA(4096 MB) */
    p.address AS pool_address,
    COUNT(st.signature) AS txn_count_24h,
    COUNT(DISTINCT st.trader_wallet) AS unique_traders_24h,
    SUM(CASE WHEN st.side = 'buy'  THEN 1 ELSE 0 END) AS buy_count_24h,
    SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) AS sell_count_24h,
    CASE
      WHEN SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END) = 0
        THEN SUM(CASE WHEN st.side = 'buy' THEN 1 ELSE 0 END)
      ELSE ROUND(
        SUM(CASE WHEN st.side = 'buy'  THEN 1 ELSE 0 END) /
        SUM(CASE WHEN st.side = 'sell' THEN 1 ELSE 0 END),
        4
      )
    END AS buy_sell_ratio,
    UTC_TIMESTAMP() AS updated_at
  FROM pools p
  LEFT JOIN swap_transactions st
    ON st.pool_address = p.address
   AND st.timestamp >= COALESCE(
     (SELECT MAX(timestamp) FROM swap_transactions),
     0
   ) - 86400000]] .. pool_where .. [[
  GROUP BY p.address]]
end

local function build_pool_stats_count_sql(shard_index, shard_count)
  local predicate = shard_predicate_sql("address", shard_index, shard_count)
  if not predicate then
    return "SELECT COUNT(*) FROM pool_stats_live"
  end

  return [[
    SELECT COUNT(*)
    FROM (
      SELECT pool_address AS address
      FROM pool_stats_live
    ) stats
    WHERE ]] .. predicate
end

function M.seed_wallet_profiles(con, cfg)
  con:query("DELETE FROM wallet_profiles")

  con:query([[
    CREATE TABLE IF NOT EXISTS prepare_wallet_profile_stage (
      `address` varchar(64) NOT NULL,
      `total_volume` decimal(20,2) DEFAULT NULL,
      `trade_count` bigint DEFAULT NULL,
      `buy_count` bigint DEFAULT NULL,
      `sell_count` bigint DEFAULT NULL,
      `pools_traded` int DEFAULT NULL,
      `avg_trade_size` decimal(16,2) DEFAULT NULL,
      `first_seen` bigint DEFAULT NULL,
      `last_seen` bigint DEFAULT NULL,
      PRIMARY KEY (`address`),
      KEY `idx_volume` (`total_volume`),
      KEY `idx_trade_count` (`trade_count`)
    )
  ]])
  con:query([[
    CREATE TABLE IF NOT EXISTS prepare_wallet_profile_bucket_checkpoints (
      `run_id` varchar(64) NOT NULL,
      `prefix` varchar(8) NOT NULL,
      `status` varchar(16) NOT NULL,
      `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
      PRIMARY KEY (`run_id`, `prefix`)
    )
  ]])

  local checkpoint_count = wallet_profile_bucket_checkpoint_count(con, cfg)
  if checkpoint_count == 0 or wallet_profile_stage_row_count(con) == 0 then
    con:query("DELETE FROM prepare_wallet_profile_stage")
    clear_wallet_profile_bucket_checkpoints(con, cfg)
  end

  local completed_buckets = load_completed_wallet_profile_buckets(con, cfg)
  for _, prefix in ipairs(wallet_profile_bucket_prefixes(WALLET_PROFILE_BUCKET_PREFIX_LENGTH)) do
    if not completed_buckets[prefix] then
      seed_wallet_profile_stage_prefix(con, prefix)
      save_wallet_profile_bucket_checkpoint(con, cfg, prefix, "completed")
    end
  end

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
    FROM prepare_wallet_profile_stage ranked
    ORDER BY ranked.total_volume DESC, ranked.trade_count DESC
    LIMIT %d
  ]], cfg.wallet_count))

  return con:query_row("SELECT COUNT(*) FROM wallet_profiles")
end

function M.seed_pool_stats(con)
  con:query("DELETE FROM pool_stats_live")
  con:query(build_pool_stats_upsert_sql())

  return con:query_row("SELECT COUNT(*) FROM pool_stats_live")
end

function M.upsert_live_pool_stats(con)
  return M.upsert_live_pool_stats_shard(con, 0, 1)
end

function M.upsert_live_pool_stats_shard(con, shard_index, shard_count)
  con:query(build_pool_stats_upsert_sql(shard_index, shard_count))
  return tonumber(con:query_row(build_pool_stats_count_sql(shard_index, shard_count))) or 0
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
        p.liquidity_usd,
        p.price_usd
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
      "price_usd",
    },
    {
      timestamp = true,
      usd_value = true,
      liquidity_usd = true,
      price_usd = true,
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
    return is_large_trade(row)
  end)
  local whale_swaps = filter_rows(swaps, function(row)
    return is_whale_trade(row)
  end)
  if #whale_swaps == 0 then
    whale_swaps = copy_and_sort(swaps, function(left, right)
      return (tonumber(left.usd_value) or 0) > (tonumber(right.usd_value) or 0)
    end)
  end
  local smart_money_swaps = filter_rows(swaps, function(row)
    return is_smart_money_trade(row)
  end)
  if #smart_money_swaps == 0 then
    smart_money_swaps = filter_rows(swaps, function(row)
      local amount = tonumber(row.usd_value) or 0
      return amount >= 5000 and normalize_trade_side(row.side) == "buy"
    end)
  end
  if #smart_money_swaps == 0 then
    smart_money_swaps = whale_swaps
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
    local _, severity = classify_swap_event(row)
    if category == "whale" then
      severity = "high"
    elseif category == "smart_money" or category == "large_trade" then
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

function M.append_live_events(con, cfg, _, event_count)
  event_count = tonumber(event_count) or 0
  if event_count <= 0 then
    return 0
  end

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
        p.liquidity_usd,
        p.price_usd
      FROM swap_transactions st
      LEFT JOIN wallet_profiles wp ON wp.address = st.trader_wallet
      LEFT JOIN pools p ON p.address = st.pool_address
      ORDER BY st.timestamp DESC
      LIMIT %d
    ]], math.max(32, event_count * 8)),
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
      "price_usd",
    },
    {
      timestamp = true,
      usd_value = true,
      liquidity_usd = true,
      price_usd = true,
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
        volume_24h
      FROM pools
      ORDER BY volume_24h DESC, liquidity_usd DESC
      LIMIT %d
    ]], math.max(16, event_count)),
    {
      "address",
      "dex",
      "token_base_symbol",
      "token_quote_symbol",
      "liquidity_usd",
      "volume_24h",
    },
    {
      liquidity_usd = true,
      volume_24h = true,
    }
  )

  if #swaps == 0 and #pools == 0 then
    return 0
  end

  local batch = {}
  local inserted = 0
  local eligible_swaps = {}
  local swap_cursor = 1
  local pool_cursor = 1

  for _, row in ipairs(swaps) do
    local event_type, severity = classify_swap_event(row)
    if event_type ~= "swap" then
      eligible_swaps[#eligible_swaps + 1] = {
        row = row,
        event_type = event_type,
        severity = severity,
      }
    end
  end

  for ordinal = 1, event_count do
    local event
    if #eligible_swaps > 0 and (swap_cursor <= #eligible_swaps or #pools == 0) then
      local selected = eligible_swaps[((swap_cursor - 1) % #eligible_swaps) + 1]
      local row = selected.row
      event = {
        event_type = selected.event_type,
        severity = selected.severity,
        description = build_swap_description(selected.event_type, row, ordinal),
        timestamp = (epoch.normalize_epoch_ms(row.timestamp) or epoch.seconds_to_ms(os.time())) + ordinal,
        pool_address = row.pool_address,
        dex = row.dex,
        trader_wallet = row.trader_wallet,
        usd_value = tonumber(row.usd_value) or 0,
      }
      swap_cursor = swap_cursor + 1
    elseif #pools > 0 then
      local pool = pools[((pool_cursor - 1) % #pools) + 1]
      local event_type = ((ordinal % 2) == 0) and "liquidity_add" or "new_pool"
      event = {
        event_type = event_type,
        severity = event_type == "new_pool" and "medium" or "low",
        description = build_pool_description(event_type, pool, ordinal),
        timestamp = epoch.seconds_to_ms(os.time()) + ordinal,
        pool_address = pool.address,
        dex = pool.dex,
        trader_wallet = nil,
        usd_value = tonumber(pool.liquidity_usd) or 0,
      }
      pool_cursor = pool_cursor + 1
    else
      local row = swaps[((ordinal - 1) % math.max(1, #swaps)) + 1]
      local event_type, severity = classify_swap_event(row)
      local amount = tonumber(row.usd_value) or 0
      event = {
        event_type = event_type,
        severity = severity,
        description = build_swap_description(event_type, row, ordinal),
        timestamp = (epoch.normalize_epoch_ms(row.timestamp) or epoch.seconds_to_ms(os.time())) + ordinal,
        pool_address = row.pool_address,
        dex = row.dex,
        trader_wallet = row.trader_wallet,
        usd_value = amount,
      }
    end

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
    inserted = inserted + 1
  end

  flush_event_batch(con, batch)
  return inserted
end

function M.prune_swap_retention(con, cfg, excess_count)
  local requested_count = math.max(0, tonumber(excess_count) or 0)
  local max_batch_size = math.max(1, tonumber((cfg or {}).live_swap_retention_delete_batch_size) or 50000)
  local delete_batch_size = math.min(requested_count, max_batch_size)
  if delete_batch_size <= 0 then
    return 0
  end

  con:query(string.format([[
    DELETE FROM swap_transactions
    ORDER BY timestamp ASC, generation_key ASC
    LIMIT %d
  ]], delete_batch_size))

  return delete_batch_size
end

function M.refresh_live_tables(con, cfg)
  local wallet_profiles = M.seed_wallet_profiles(con, cfg)
  local pool_stats = M.seed_pool_stats(con)
  local events = M.seed_events(con, cfg)
  return wallet_profiles, pool_stats, events
end

return M
