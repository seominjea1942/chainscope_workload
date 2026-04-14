local dataset_guardrails = require("dataset_guardrails")
local external_catalog = require("external_catalog")
local reference = require("reference")
local sql_util = require("sql_util")
local universe = require("universe")

local M = {}

local sql_quote = sql_util.quote
local sql_value = sql_util.value

local function resolve_static_batch_size(cfg)
  local requested = math.floor(tonumber((cfg or {}).insert_batch_size) or 500)
  if requested < 1 then
    requested = 1
  end
  if requested > 1000 then
    requested = 1000
  end
  return requested
end

local function utc_datetime(offset_seconds)
  return os.date("!%Y-%m-%d %H:%M:%S", os.time() - (offset_seconds or 0))
end

local function clamp(value, min_value, max_value)
  if value < min_value then
    return min_value
  end

  if value > max_value then
    return max_value
  end

  return value
end

local function parse_boolean_like(value)
  if value == true or value == 1 or value == "1" then
    return true
  end
  if value == false or value == 0 or value == "0" or value == nil then
    return false
  end
  if type(value) == "string" then
    local normalized = value:lower()
    return normalized == "true" or normalized == "yes" or normalized == "on"
  end
  return false
end

local function db_datetime_from_snapshot(snapshot_at)
  local value = tostring(snapshot_at or "1970-01-01T00:00:00Z")
  value = value:gsub("T", " ")
  value = value:gsub("Z$", "")
  return value
end

local function tier_for_index(index, total)
  if index <= math.max(5, math.floor(total * 0.10)) then
    return "head"
  end

  if index <= math.max(20, math.floor(total * 0.40)) then
    return "mid"
  end

  return "tail"
end

local function make_token_address(index)
  return string.format("tok_%05d", index)
end

local function make_pool_address(index)
  return string.format("pool_%05d", index)
end

local function token_category(token)
  if token.is_quote == 1 then
    return "quote"
  end
  if token.tier == "head" then
    return "bluechip"
  end
  if token.tier == "mid" then
    return "community"
  end
  return "meme"
end

local function token_decimals(token)
  if token.is_quote == 1 and (token.symbol == "USDC" or token.symbol == "USDT") then
    return 6
  end
  return 9
end

local function build_static_tokens()
  local tokens = {}

  for _, asset in ipairs(reference.quote_assets) do
    tokens[#tokens + 1] = {
      symbol = asset.symbol,
      name = asset.name,
      tier = asset.tier,
      price_seed_usd = asset.price_usd,
      is_quote = 1,
    }
  end

  for _, asset in ipairs(reference.named_assets) do
    tokens[#tokens + 1] = {
      symbol = asset.symbol,
      name = asset.name,
      tier = asset.tier,
      price_seed_usd = asset.price_usd,
      is_quote = 0,
    }
  end

  return tokens
end

local function normalize_imported_tokens(imported_tokens)
  local tokens = {}

  for _, token in ipairs(imported_tokens or {}) do
    local snapshot_at = db_datetime_from_snapshot(token.snapshot_at)
    local is_quote = parse_boolean_like(token.is_quote) and 1 or 0
    local tier = token.tier or (is_quote == 1 and "head" or "mid")
    tokens[#tokens + 1] = {
      address = token.address,
      name = token.name,
      symbol = token.symbol,
      decimals = tonumber(token.decimals) or token_decimals({is_quote = is_quote, symbol = token.symbol}),
      logo_url = token.logo_url or token.logo_uri,
      coingecko_id = token.coingecko_id,
      created_at = snapshot_at,
      search_popularity = tonumber(token.search_popularity) or math.max(25, #(token.source_tags or {}) * 25),
      category = token.category or (is_quote == 1 and "quote" or "token"),

      tier = tier,
      is_quote = is_quote,
      price_seed_usd = tonumber(token.price_seed_usd) or 1.0,
      imported = true,
    }
  end

  return tokens
end

local function build_synthetic_token(index, total)
  local prefix = reference.synthetic_prefixes[((index - 1) % #reference.synthetic_prefixes) + 1]
  local suffix = reference.synthetic_suffixes[(((index - 1) * 3) % #reference.synthetic_suffixes) + 1]
  local tier = tier_for_index(index, total)
  local base_price

  if tier == "head" then
    base_price = 8.0 + (index % 7) * 2.5
  elseif tier == "mid" then
    base_price = 0.35 + (index % 19) * 0.18
  else
    base_price = 0.0009 + (index % 31) * 0.006
  end

  return {
    symbol = string.format("%s%02d", string.upper(prefix:sub(1, 3)), index % 100),
    name = string.format("%s %s", prefix, suffix),
    tier = tier,
    price_seed_usd = base_price,
    is_quote = 0,
  }
end

local function finalize_token_records(raw_tokens, cfg, imported_tokens)
  local tokens = {}
  local used_addresses = {}

  for _, token in ipairs(imported_tokens or {}) do
    used_addresses[token.address] = true
    tokens[#tokens + 1] = token
  end

  local target_count = imported_tokens and math.max(cfg.token_count, #imported_tokens) or cfg.token_count
  local synthetic_index = 1

  while #tokens < target_count do
    local index = #tokens + 1
    local template = raw_tokens[index]
    if not template then
      template = build_synthetic_token(index, target_count)
    end

    local age_hours = 72 + (index * 13 % 720)
    local address = make_token_address(synthetic_index)
    while used_addresses[address] do
      synthetic_index = synthetic_index + 1
      address = make_token_address(synthetic_index)
    end

    synthetic_index = synthetic_index + 1
    local token = {
      address = address,
      name = template.name,
      symbol = template.symbol,
      decimals = token_decimals(template),
      logo_url = nil,
      coingecko_id = nil,
      created_at = utc_datetime(age_hours * 3600),
      search_popularity = math.max(20, math.floor((target_count - index + 1) * 1.5)),
      category = token_category(template),

      tier = template.tier or tier_for_index(index, target_count),
      is_quote = template.is_quote or 0,
      price_seed_usd = template.price_seed_usd,
    }

    tokens[#tokens + 1] = token
    used_addresses[address] = true
  end

  return tokens
end

local function build_token_index(tokens)
  local token_by_address = {}
  for _, token in ipairs(tokens) do
    token_by_address[token.address] = token
  end
  return token_by_address
end

local function split_tokens(tokens)
  local quote_tokens = {}
  local base_tokens = {}

  for _, token in ipairs(tokens) do
    if token.is_quote == 1 then
      quote_tokens[#quote_tokens + 1] = token
    else
      base_tokens[#base_tokens + 1] = token
    end
  end

  return quote_tokens, base_tokens
end

local function count_split(total, bias)
  local buys = math.max(0, math.floor(total * bias))
  return buys, math.max(0, total - buys)
end

local function clamp_imported_price_change(value, min_value, max_value)
  if value == nil then
    return nil
  end
  return clamp(tonumber(value) or 0, min_value, max_value)
end

local function build_pool_record(index, base_token, quote_token, numeric_seed, cfg)
  local dex_names = reference.dex_names
  local dex = dataset_guardrails.normalize_dex_name(dex_names[((index - 1) % #dex_names) + 1])
  local tier_multiplier

  if base_token.tier == "head" then
    tier_multiplier = 1.00
  elseif base_token.tier == "mid" then
    tier_multiplier = 0.72
  else
    tier_multiplier = 0.42
  end

  local heat_score = clamp(tier_multiplier + ((index * 7) % 11) * 0.035, 0.15, 1.35)
  local volatility_hint = clamp(0.12 + ((index * 9) % 17) * 0.045, 0.12, 0.95)
  local liquidity_usd = math.floor((base_token.price_seed_usd * 45000 * heat_score) + (index % 9) * 25000)
  local volume_24h = math.floor(liquidity_usd * (0.08 + heat_score * 0.17))
  local price_usd = dataset_guardrails.normalize_price_usd(base_token.price_seed_usd / quote_token.price_seed_usd)
  local age_hours = 24 + (index * 11 % 1440)
  local price_change_24h = clamp((((index * 13) % 31) - 15) * (0.9 + heat_score), -45, 180)
  local price_change_6h = clamp(price_change_24h * 0.56, -30, 110)
  local price_change_1h = clamp(price_change_24h * 0.18 + (((index * 5) % 9) - 4), -14, 35)
  local price_change_5m = clamp(price_change_1h * 0.22, -6, 10)
  local volume_6h = dataset_guardrails.derive_volume_6h(volume_24h)
  local volume_1h = dataset_guardrails.derive_volume_1h(volume_24h)
  local volume_5m = dataset_guardrails.derive_volume_5m(volume_24h)
  local txn_count_24h = math.max(18, math.floor(volume_24h / math.max(45, price_usd * 320)))
  local txn_count_1h = math.max(4, math.floor(txn_count_24h * 0.11))
  local txn_count_5m = math.max(1, math.floor(txn_count_24h * 0.018))
  local buy_bias = clamp(0.50 + (price_change_24h / 200.0), 0.34, 0.72)
  local txns_24h_buys, txns_24h_sells = count_split(txn_count_24h, buy_bias)
  local txns_1h_buys, txns_1h_sells = count_split(txn_count_1h, buy_bias)
  local txns_5m_buys, txns_5m_sells = count_split(txn_count_5m, buy_bias)
  local market_cap = math.floor(base_token.price_seed_usd * (base_token.tier == "head" and 20000000 or base_token.tier == "mid" and 6000000 or 900000))
  local fdv = math.floor(market_cap * (1.05 + ((index % 7) * 0.05)))

  return dataset_guardrails.apply_pool_record_guardrails({
    address = make_pool_address(index),
    dex = dex,
    token_base_symbol = base_token.symbol,
    token_base_address = base_token.address,
    token_quote_symbol = quote_token.symbol,
    token_quote_address = quote_token.address,
    price_usd = price_usd,
    price_change_5m = price_change_5m,
    price_change_1h = price_change_1h,
    price_change_6h = price_change_6h,
    price_change_24h = price_change_24h,
    volume_5m = volume_5m,
    volume_1h = volume_1h,
    volume_6h = volume_6h,
    volume_24h = volume_24h,
    liquidity_usd = liquidity_usd,
    market_cap = market_cap,
    fdv = fdv,
    txns_5m_buys = txns_5m_buys,
    txns_5m_sells = txns_5m_sells,
    txns_1h_buys = txns_1h_buys,
    txns_1h_sells = txns_1h_sells,
    txns_24h_buys = txns_24h_buys,
    txns_24h_sells = txns_24h_sells,
    pool_created_at = utc_datetime(age_hours * 3600),
    last_updated = utc_datetime(math.max(1, age_hours - 1) * 3600),
    pool_type = "AMM",

    numeric_seed = numeric_seed or index,
    heat_score = heat_score,
    volatility_hint = volatility_hint,
    age_hours = age_hours,
  })
end

local function build_pools(tokens, cfg)
  local quote_tokens, base_tokens = split_tokens(tokens)
  if #quote_tokens == 0 or #base_tokens == 0 then
    return {}
  end

  local pools = {}
  for index = 1, cfg.pool_count do
    local base_token = base_tokens[((index - 1) % #base_tokens) + 1]
    local quote_token = quote_tokens[(((index - 1) * 5) % #quote_tokens) + 1]
    pools[#pools + 1] = build_pool_record(index, base_token, quote_token, index, cfg)
  end

  return pools
end

local function normalize_imported_pools(imported_pools, token_by_address)
  local pools = {}

  for _, pool in ipairs(imported_pools or {}) do
    local base_token = token_by_address[pool.token_base_address] or {symbol = "BASE", price_seed_usd = 1.0, tier = "mid"}
    local quote_token = token_by_address[pool.token_quote_address] or {symbol = "QUOTE", price_seed_usd = 1.0, tier = "head"}
    local numeric_seed = tonumber(pool.numeric_seed) or tonumber(tostring(pool.address):match("(%d+)$")) or (#pools + 1)
    local baseline_record = build_pool_record(#pools + 1, base_token, quote_token, numeric_seed)
    local record = {}
    for key, value in pairs(baseline_record) do
      record[key] = value
    end
    local snapshot_at = db_datetime_from_snapshot(pool.snapshot_at)

    record.address = pool.address
    record.dex = pool.dex or pool.dex_id or baseline_record.dex
    record.token_base_address = pool.token_base_address
    record.token_quote_address = pool.token_quote_address
    record.token_base_symbol = pool.token_base_symbol or base_token.symbol
    record.token_quote_symbol = pool.token_quote_symbol or quote_token.symbol
    record.price_usd = tonumber(pool.price_usd)
    record.liquidity_usd = tonumber(pool.liquidity_usd)
    record.volume_24h = tonumber(pool.volume_24h) or tonumber(pool.volume_24h_usd)
    record.volume_6h = tonumber(pool.volume_6h)
    record.volume_1h = tonumber(pool.volume_1h)
    record.volume_5m = tonumber(pool.volume_5m)
    record.market_cap = tonumber(pool.market_cap) or record.market_cap
    record.fdv = tonumber(pool.fdv) or record.fdv
    record.pool_created_at = db_datetime_from_snapshot(pool.pool_created_at or pool.pair_created_at or snapshot_at)
    record.last_updated = snapshot_at
    record.pool_type = pool.pool_type or "AMM"
    record.price_change_24h = clamp_imported_price_change(pool.price_change_24h, -95.0, 350.0) or record.price_change_24h
    record.price_change_6h = clamp_imported_price_change(pool.price_change_6h, -70.0, 180.0) or clamp(record.price_change_24h * 0.56, -30, 110)
    record.price_change_1h = clamp_imported_price_change(pool.price_change_1h, -35.0, 90.0) or clamp(record.price_change_24h * 0.18, -14, 35)
    record.price_change_5m = clamp_imported_price_change(pool.price_change_5m, -12.0, 25.0) or clamp(record.price_change_1h * 0.22, -6, 10)
    record.txns_24h_buys = tonumber(pool.txns_24h_buys) or tonumber(pool.txns_24h_buy_count) or record.txns_24h_buys
    record.txns_24h_sells = tonumber(pool.txns_24h_sells) or tonumber(pool.txns_24h_sell_count) or record.txns_24h_sells
    record.txns_1h_buys = tonumber(pool.txns_1h_buys) or record.txns_1h_buys
    record.txns_1h_sells = tonumber(pool.txns_1h_sells) or record.txns_1h_sells
    record.txns_5m_buys = tonumber(pool.txns_5m_buys) or record.txns_5m_buys
    record.txns_5m_sells = tonumber(pool.txns_5m_sells) or record.txns_5m_sells
    dataset_guardrails.apply_pool_record_guardrails(record, baseline_record)
    record.imported = true

    pools[#pools + 1] = record
  end

  return pools
end

local function build_merged_pools(tokens, cfg, imported_pools)
  if not imported_pools then
    return build_pools(tokens, cfg)
  end

  local pools = {}
  local used_addresses = {}

  for _, pool in ipairs(imported_pools) do
    used_addresses[pool.address] = true
    pools[#pools + 1] = pool
  end

  local target_count = math.max(cfg.pool_count, #imported_pools)
  if #pools >= target_count then
    return pools
  end

  local quote_tokens, base_tokens = split_tokens(tokens)
  if #quote_tokens == 0 or #base_tokens == 0 then
    return pools
  end

  local synthetic_index = 1
  while #pools < target_count do
    local base_token = base_tokens[((synthetic_index - 1) % #base_tokens) + 1]
    local quote_token = quote_tokens[(((synthetic_index - 1) * 5) % #quote_tokens) + 1]
    local address = make_pool_address(synthetic_index)

    while used_addresses[address] do
      synthetic_index = synthetic_index + 1
      address = make_pool_address(synthetic_index)
    end

    local pool = build_pool_record(synthetic_index, base_token, quote_token, synthetic_index, cfg)
    pool.address = address
    pools[#pools + 1] = pool
    used_addresses[address] = true
    synthetic_index = synthetic_index + 1
  end

  return pools
end

local function build_token_safety(tokens, pools)
  local pool_count_by_token = {}
  local heat_by_token = {}
  local safety_rows = {}

  for _, pool in ipairs(pools) do
    pool_count_by_token[pool.token_base_address] = (pool_count_by_token[pool.token_base_address] or 0) + 1
    heat_by_token[pool.token_base_address] = (heat_by_token[pool.token_base_address] or 0) + (pool.heat_score or 0.3)
  end

  for _, token in ipairs(tokens) do
    local pool_count = pool_count_by_token[token.address] or 0
    local avg_heat = pool_count > 0 and ((heat_by_token[token.address] or 0) / pool_count) or 0.20
    local holder_count
    local top10_holder_pct
    local risk_score

    if token.is_quote == 1 then
      holder_count = 25000 + pool_count * 2500
      top10_holder_pct = 6.5
      risk_score = 5
    elseif token.tier == "head" then
      holder_count = 18000 + pool_count * 3200
      top10_holder_pct = clamp(11.0 - avg_heat * 2.0, 4.5, 14.0)
      risk_score = clamp(math.floor(18 - avg_heat * 5), 6, 22)
    elseif token.tier == "mid" then
      holder_count = 3500 + pool_count * 900
      top10_holder_pct = clamp(24.0 - avg_heat * 3.0, 12.0, 32.0)
      risk_score = clamp(math.floor(38 - avg_heat * 8), 18, 48)
    else
      holder_count = 400 + pool_count * 220
      top10_holder_pct = clamp(52.0 - avg_heat * 4.0, 25.0, 68.0)
      risk_score = clamp(math.floor(72 - avg_heat * 6), 42, 84)
    end

    safety_rows[#safety_rows + 1] = {
      token_address = token.address,
      holder_count = holder_count,
      is_mintable = token.is_quote == 1 and 0 or ((pool_count + #token.symbol) % 7 == 0 and 1 or 0),
      is_freezable = token.is_quote == 1 and 0 or ((pool_count + #token.name) % 9 == 0 and 1 or 0),
      top10_holder_pct = top10_holder_pct,
      updated_at = utc_datetime(0),
      is_verified = (token.is_quote == 1 or token.tier == "head") and 1 or 0,
      is_lp_burned = pool_count > 0 and 1 or 0,
      lp_locked = pool_count > 1 and 1 or 0,
      risk_score = risk_score,
    }
  end

  return safety_rows
end

local function insert_rows_batched(con, table_name, columns, values_rows, batch_size)
  if #values_rows == 0 then
    return
  end

  for start_index = 1, #values_rows, batch_size do
    local stop_index = math.min(start_index + batch_size - 1, #values_rows)
    local batch = {}
    for index = start_index, stop_index do
      batch[#batch + 1] = values_rows[index]
    end
    con:query(string.format(
      "INSERT INTO %s (%s) VALUES %s",
      table_name,
      table.concat(columns, ", "),
      table.concat(batch, ",")
    ))
  end
end

local function insert_tokens(con, tokens, batch_size)
  local values_rows = {}
  for _, token in ipairs(tokens) do
    values_rows[#values_rows + 1] = string.format(
      "(%s, %s, %s, %d, %s, %s, %s, %d, %s)",
      sql_quote(token.address),
      sql_quote(token.name),
      sql_quote(token.symbol),
      tonumber(token.decimals) or 9,
      sql_value(token.logo_url),
      sql_value(token.coingecko_id),
      sql_quote(token.created_at),
      tonumber(token.search_popularity) or 0,
      sql_quote(token.category or token_category(token))
    )
  end

  insert_rows_batched(
    con,
    "tokens",
    {"address", "name", "symbol", "decimals", "logo_url", "coingecko_id", "created_at", "search_popularity", "category"},
    values_rows,
    batch_size
  )
end

local function insert_pools(con, pools, batch_size)
  local values_rows = {}
  for _, pool in ipairs(pools) do
    values_rows[#values_rows + 1] = string.format(
      "(%s, %s, %s, %s, %s, %s, %.10f, %.4f, %.4f, %.4f, %.4f, %.2f, %.2f, %.2f, %.2f, %.2f, %.2f, %.2f, %d, %d, %d, %d, %d, %d, %s, %s, %s)",
      sql_quote(pool.address),
      sql_value(pool.dex),
      sql_value(pool.token_base_symbol),
      sql_value(pool.token_base_address),
      sql_value(pool.token_quote_symbol),
      sql_value(pool.token_quote_address),
      tonumber(pool.price_usd) or 0,
      tonumber(pool.price_change_5m) or 0,
      tonumber(pool.price_change_1h) or 0,
      tonumber(pool.price_change_6h) or 0,
      tonumber(pool.price_change_24h) or 0,
      tonumber(pool.volume_5m) or 0,
      tonumber(pool.volume_1h) or 0,
      tonumber(pool.volume_6h) or 0,
      tonumber(pool.volume_24h) or 0,
      tonumber(pool.liquidity_usd) or 0,
      tonumber(pool.market_cap) or 0,
      tonumber(pool.fdv) or 0,
      tonumber(pool.txns_5m_buys) or 0,
      tonumber(pool.txns_5m_sells) or 0,
      tonumber(pool.txns_1h_buys) or 0,
      tonumber(pool.txns_1h_sells) or 0,
      tonumber(pool.txns_24h_buys) or 0,
      tonumber(pool.txns_24h_sells) or 0,
      sql_value(pool.pool_created_at),
      sql_value(pool.last_updated),
      sql_value(pool.pool_type or "AMM")
    )
  end

  insert_rows_batched(
    con,
    "pools",
    {"address", "dex", "token_base_symbol", "token_base_address", "token_quote_symbol", "token_quote_address", "price_usd", "price_change_5m", "price_change_1h", "price_change_6h", "price_change_24h", "volume_5m", "volume_1h", "volume_6h", "volume_24h", "liquidity_usd", "market_cap", "fdv", "txns_5m_buys", "txns_5m_sells", "txns_1h_buys", "txns_1h_sells", "txns_24h_buys", "txns_24h_sells", "pool_created_at", "last_updated", "pool_type"},
    values_rows,
    batch_size
  )
end

local function insert_token_safety(con, safety_rows, batch_size)
  local values_rows = {}
  for _, row in ipairs(safety_rows) do
    values_rows[#values_rows + 1] = string.format(
      "(%s, %d, %d, %d, %.2f, %s, %d, %d, %d, %d)",
      sql_quote(row.token_address),
      tonumber(row.holder_count) or 0,
      tonumber(row.is_mintable) or 0,
      tonumber(row.is_freezable) or 0,
      tonumber(row.top10_holder_pct) or 0,
      sql_quote(row.updated_at),
      tonumber(row.is_verified) or 0,
      tonumber(row.is_lp_burned) or 0,
      tonumber(row.lp_locked) or 0,
      tonumber(row.risk_score) or 0
    )
  end

  insert_rows_batched(
    con,
    "token_safety",
    {"token_address", "holder_count", "is_mintable", "is_freezable", "top10_holder_pct", "updated_at", "is_verified", "is_lp_burned", "lp_locked", "risk_score"},
    values_rows,
    batch_size
  )
end

function M.seed(con, cfg)
  local imported_catalog
  if cfg.catalog_path and cfg.catalog_path ~= "" then
    imported_catalog = external_catalog.load(cfg.catalog_path)
  end

  local built = universe.build(imported_catalog, cfg)
  local tokens = built.tokens
  local pools = built.pools
  local safety_rows = build_token_safety(tokens, pools)
  local batch_size = resolve_static_batch_size(cfg)

  con:query("DELETE FROM token_safety")
  con:query("DELETE FROM pools")
  con:query("DELETE FROM tokens")

  insert_tokens(con, tokens, batch_size)
  insert_pools(con, pools, batch_size)
  insert_token_safety(con, safety_rows, batch_size)

  return {
    tokens = tokens,
    pools = pools,
    token_safety = safety_rows,
  }
end

return M
