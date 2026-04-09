local dataset_guardrails = require("dataset_guardrails")
local reference = require("reference")
local synthetic_identity = require("synthetic_identity")
local trade_shape = require("trade_shape")

local M = {}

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

local function token_category(token)
  if token.category and token.category ~= "" then
    return token.category
  end
  if token.is_quote == 1 then
    return "quote"
  end
  if token.tier == "head" then
    return "defi"
  end
  if token.tier == "mid" then
    return "infrastructure"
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
      address = asset.address,
      symbol = asset.symbol,
      name = asset.name,
      tier = asset.tier,
      price_seed_usd = asset.price_usd,
      is_quote = 1,
    }
  end

  for _, asset in ipairs(reference.named_assets) do
    tokens[#tokens + 1] = {
      address = asset.address,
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
  local profile = synthetic_identity.token_profile(index)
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
    symbol = profile.symbol,
    name = profile.name,
    category = profile.category,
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
  local synthetic_address_index = 1
  local synthetic_token_index = 1

  while #tokens < target_count do
    local index = #tokens + 1
    local template = raw_tokens[index]
    if not template then
      template = build_synthetic_token(synthetic_token_index, target_count)
      synthetic_token_index = synthetic_token_index + 1
    end

    local age_hours = 72 + (index * 13 % 720)
    local address = template.address
    if not address or address == "" then
      address = synthetic_identity.token_address(synthetic_address_index)
      while used_addresses[address] do
        synthetic_address_index = synthetic_address_index + 1
        address = synthetic_identity.token_address(synthetic_address_index)
      end
      synthetic_address_index = synthetic_address_index + 1
    end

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

local function synthetic_variation_seed(cfg)
  local configured_seed = tonumber(cfg and cfg.seed) or 0
  if configured_seed > 0 then
    return configured_seed
  end

  if cfg and cfg._synthetic_variation_seed == nil then
    cfg._synthetic_variation_seed = os.time() + math.floor(os.clock() * 1000000)
  end

  return cfg and cfg._synthetic_variation_seed or (os.time() + math.floor(os.clock() * 1000000))
end

local function count_split(total, bias, salt, cfg)
  return trade_shape.organic_count_split(total, bias, salt, synthetic_variation_seed(cfg))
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
  local seed_key = tostring(numeric_seed or index)
  local txns_24h_buys, txns_24h_sells = count_split(txn_count_24h, buy_bias, "24h:" .. seed_key, cfg)
  local txns_1h_buys, txns_1h_sells = count_split(txn_count_1h, buy_bias, "1h:" .. seed_key, cfg)
  local txns_5m_buys, txns_5m_sells = count_split(txn_count_5m, buy_bias, "5m:" .. seed_key, cfg)
  local market_cap = math.floor(base_token.price_seed_usd * (base_token.tier == "head" and 20000000 or base_token.tier == "mid" and 6000000 or 900000))
  local fdv = math.floor(market_cap * (1.05 + ((index % 7) * 0.05)))

  return dataset_guardrails.apply_pool_record_guardrails({
    address = synthetic_identity.pool_address(index),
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

local function normalize_imported_pools(imported_pools, token_by_address, cfg)
  local pools = {}

  for _, pool in ipairs(imported_pools or {}) do
    local base_token = token_by_address[pool.token_base_address] or {symbol = "BASE", price_seed_usd = 1.0, tier = "mid"}
    local quote_token = token_by_address[pool.token_quote_address] or {symbol = "QUOTE", price_seed_usd = 1.0, tier = "head"}
    local numeric_seed = tonumber(pool.numeric_seed) or tonumber(tostring(pool.address):match("(%d+)$")) or (#pools + 1)
    local baseline_record = build_pool_record(#pools + 1, base_token, quote_token, numeric_seed, cfg)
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
    local address = synthetic_identity.pool_address(synthetic_index)

    while used_addresses[address] do
      synthetic_index = synthetic_index + 1
      address = synthetic_identity.pool_address(synthetic_index)
    end

    local pool = build_pool_record(synthetic_index, base_token, quote_token, synthetic_index, cfg)
    pool.address = address
    pools[#pools + 1] = pool
    used_addresses[address] = true
    synthetic_index = synthetic_index + 1
  end

  return pools
end

local function stable_hash(text)
  local hash = 0
  for index = 1, #text do
    hash = (hash * 131 + text:byte(index)) % 2147483647
  end
  return hash
end

local function assign_pool_tier(index, total, cfg)
  local hot_count = math.max(0, math.min(total, tonumber(cfg.hot_pool_count) or 0))
  local warm_count = math.max(0, math.min(total - hot_count, tonumber(cfg.warm_pool_count) or 0))

  if index <= hot_count then
    return "hot"
  end
  if index <= hot_count + warm_count then
    return "warm"
  end
  return "cold"
end

local function assign_pool_metadata(pools, cfg)
  local tier_counts = {hot = 0, warm = 0, cold = 0}
  local shard_count = math.max(1, tonumber(cfg.shard_count) or 1)
  local ranked = {}

  for index, pool in ipairs(pools) do
    ranked[index] = pool
  end

  table.sort(ranked, function(left, right)
    local left_volume = tonumber(left.volume_24h) or 0
    local right_volume = tonumber(right.volume_24h) or 0
    if left_volume ~= right_volume then
      return left_volume > right_volume
    end

    local left_liquidity = tonumber(left.liquidity_usd) or 0
    local right_liquidity = tonumber(right.liquidity_usd) or 0
    if left_liquidity ~= right_liquidity then
      return left_liquidity > right_liquidity
    end

    return tostring(left.address or "") < tostring(right.address or "")
  end)

  for index, pool in ipairs(ranked) do
    local tier = assign_pool_tier(index, #pools, cfg)
    pool.generation_tier = tier
    pool.home_shard = stable_hash(pool.address) % shard_count
    tier_counts[tier] = tier_counts[tier] + 1
  end

  return tier_counts
end

function M.build(imported_catalog, cfg)
  local raw_tokens = build_static_tokens()
  local imported_tokens = imported_catalog and normalize_imported_tokens(imported_catalog.tokens) or nil
  local tokens = finalize_token_records(raw_tokens, cfg, imported_tokens)
  local token_by_address = build_token_index(tokens)
  local imported_pools = imported_catalog and normalize_imported_pools(imported_catalog.pools, token_by_address, cfg) or nil
  local pools = build_merged_pools(tokens, cfg, imported_pools)
  local pool_tiers = assign_pool_metadata(pools, cfg)

  return {
    tokens = tokens,
    pools = pools,
    manifest = {
      token_count = #tokens,
      pool_count = #pools,
      shard_count = math.max(1, tonumber(cfg.shard_count) or 1),
      pool_tiers = pool_tiers,
    },
  }
end

return M
