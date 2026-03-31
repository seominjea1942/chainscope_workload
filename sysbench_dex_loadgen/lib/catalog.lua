local external_catalog = require("external_catalog")
local reference = require("reference")

local M = {}

local function utc_datetime(offset_seconds)
  return os.date("!%Y-%m-%d %H:%M:%S", os.time() - (offset_seconds or 0))
end

local function sql_quote(value)
  local text = tostring(value)
  text = text:gsub("\\", "\\\\")
  text = text:gsub("'", "''")
  return "'" .. text .. "'"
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

local function normalize_chain_id(value)
  if type(value) == "number" then
    return value
  end
  if value == "solana" or value == nil or value == "" then
    return 1
  end
  return tonumber(value) or 1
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
    tokens[#tokens + 1] = {
      address = token.address,
      symbol = token.symbol,
      name = token.name,
      tier = token.tier or "mid",
      is_quote = parse_boolean_like(token.is_quote) and 1 or 0,
      price_seed_usd = tonumber(token.price_seed_usd) or 1.0,
      chain_id = normalize_chain_id(token.chain_id),
      created_at = snapshot_at,
      updated_at = snapshot_at,
      imported = true,
    }
  end

  return tokens
end

local function normalize_imported_pools(imported_pools)
  local pools = {}

  for _, pool in ipairs(imported_pools or {}) do
    local snapshot_at = db_datetime_from_snapshot(pool.snapshot_at)
    local age_hours = math.max(1, math.floor(tonumber(pool.age_hours) or 24))
    pools[#pools + 1] = {
      address = pool.address,
      token_base_address = pool.token_base_address,
      token_quote_address = pool.token_quote_address,
      price_usd = tonumber(pool.price_usd) or 1.0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0.0,
      volume_24h_usd = tonumber(pool.volume_24h_usd) or 0.0,
      heat_score = tonumber(pool.heat_score) or 0.5,
      volatility_score = tonumber(pool.volatility_score) or 0.2,
      age_hours = age_hours,
      created_at = snapshot_at,
      updated_at = snapshot_at,
      numeric_seed = tonumber(pool.numeric_seed) or 1,
      imported = true,
    }
  end

  return pools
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
    tokens[#tokens + 1] = {
      address = address,
      symbol = template.symbol,
      name = template.name,
      tier = template.tier or tier_for_index(index, target_count),
      is_quote = template.is_quote or 0,
      price_seed_usd = template.price_seed_usd,
      chain_id = 1,
      created_at = utc_datetime(age_hours * 3600),
      updated_at = utc_datetime((age_hours - 2) * 3600),
    }
    used_addresses[address] = true
  end

  return tokens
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

local function build_pools(tokens, cfg)
  local quote_tokens, base_tokens = split_tokens(tokens)
  if #quote_tokens == 0 or #base_tokens == 0 then
    return {}
  end
  local pools = {}

  for index = 1, cfg.pool_count do
    local base_token = base_tokens[((index - 1) % #base_tokens) + 1]
    local quote_token = quote_tokens[(((index - 1) * 5) % #quote_tokens) + 1]
    local heat_multiplier

    if base_token.tier == "head" then
      heat_multiplier = 1.00
    elseif base_token.tier == "mid" then
      heat_multiplier = 0.72
    else
      heat_multiplier = 0.42
    end

    local heat_score = clamp(heat_multiplier + ((index * 7) % 11) * 0.035, 0.15, 1.35)
    local volatility_score = clamp(0.12 + ((index * 9) % 17) * 0.045, 0.12, 0.95)
    local liquidity_usd = math.floor((base_token.price_seed_usd * 45000 * heat_score) + (index % 9) * 25000)
    local volume_24h_usd = math.floor(liquidity_usd * (0.08 + heat_score * 0.17))
    local age_hours = 24 + (index * 11 % 1440)

    pools[#pools + 1] = {
      address = make_pool_address(index),
      token_base_address = base_token.address,
      token_quote_address = quote_token.address,
      price_usd = clamp(base_token.price_seed_usd / quote_token.price_seed_usd, 0.00000001, 250000.0),
      liquidity_usd = liquidity_usd,
      volume_24h_usd = volume_24h_usd,
      heat_score = heat_score,
      volatility_score = volatility_score,
      age_hours = age_hours,
      created_at = utc_datetime(age_hours * 3600),
      updated_at = utc_datetime(math.max(1, age_hours - 4) * 3600),
    }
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
    local heat_multiplier

    if base_token.tier == "head" then
      heat_multiplier = 1.00
    elseif base_token.tier == "mid" then
      heat_multiplier = 0.72
    else
      heat_multiplier = 0.42
    end

    local heat_score = clamp(heat_multiplier + ((synthetic_index * 7) % 11) * 0.035, 0.15, 1.35)
    local volatility_score = clamp(0.12 + ((synthetic_index * 9) % 17) * 0.045, 0.12, 0.95)
    local liquidity_usd = math.floor((base_token.price_seed_usd * 45000 * heat_score) + (synthetic_index % 9) * 25000)
    local volume_24h_usd = math.floor(liquidity_usd * (0.08 + heat_score * 0.17))
    local age_hours = 24 + (synthetic_index * 11 % 1440)
    local address = make_pool_address(synthetic_index)

    while used_addresses[address] do
      synthetic_index = synthetic_index + 1
      address = make_pool_address(synthetic_index)
    end

    pools[#pools + 1] = {
      address = address,
      token_base_address = base_token.address,
      token_quote_address = quote_token.address,
      price_usd = clamp(base_token.price_seed_usd / quote_token.price_seed_usd, 0.00000001, 250000.0),
      liquidity_usd = liquidity_usd,
      volume_24h_usd = volume_24h_usd,
      heat_score = heat_score,
      volatility_score = volatility_score,
      age_hours = age_hours,
      created_at = utc_datetime(age_hours * 3600),
      updated_at = utc_datetime(math.max(1, age_hours - 4) * 3600),
    }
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
    heat_by_token[pool.token_base_address] = (heat_by_token[pool.token_base_address] or 0) + pool.heat_score
  end

  for _, token in ipairs(tokens) do
    local pool_count = pool_count_by_token[token.address] or 0
    local avg_heat = 0
    local base_score
    local holder_count
    local risk_level

    if pool_count > 0 then
      avg_heat = heat_by_token[token.address] / pool_count
    end

    if token.tier == "head" then
      base_score = 86
      holder_count = 18000 + pool_count * 3200
    elseif token.tier == "mid" then
      base_score = 70
      holder_count = 3500 + pool_count * 900
    else
      base_score = 48
      holder_count = 400 + pool_count * 220
    end

    local safety_score = clamp(base_score + avg_heat * 6 + (token.is_quote == 1 and 8 or 0), 22, 99.5)
    if safety_score >= 82 then
      risk_level = "low"
    elseif safety_score >= 62 then
      risk_level = "medium"
    else
      risk_level = "high"
    end

    safety_rows[#safety_rows + 1] = {
      token_address = token.address,
      safety_score = safety_score,
      holder_count = holder_count,
      risk_level = risk_level,
      flags_json = string.format(
        '{"tier":"%s","quoted":%s,"pool_count":%d}',
        token.tier,
        token.is_quote == 1 and "true" or "false",
        pool_count
      ),
      updated_at = utc_datetime(0),
    }
  end

  return safety_rows
end

local function insert_tokens(con, tokens)
  for _, token in ipairs(tokens) do
    con:query(string.format(
      "INSERT INTO tokens (address, symbol, name, chain_id, tier, is_quote, created_at, updated_at) VALUES (%s, %s, %s, %d, %s, %d, %s, %s)",
      sql_quote(token.address),
      sql_quote(token.symbol),
      sql_quote(token.name),
      token.chain_id,
      sql_quote(token.tier),
      token.is_quote,
      sql_quote(token.created_at),
      sql_quote(token.updated_at)
    ))
  end
end

local function insert_pools(con, pools)
  for _, pool in ipairs(pools) do
    con:query(string.format(
      "INSERT INTO pools (address, token_base_address, token_quote_address, price_usd, liquidity_usd, volume_24h_usd, heat_score, volatility_score, age_hours, created_at, updated_at) VALUES (%s, %s, %s, %.10f, %.2f, %.2f, %.4f, %.4f, %d, %s, %s)",
      sql_quote(pool.address),
      sql_quote(pool.token_base_address),
      sql_quote(pool.token_quote_address),
      pool.price_usd,
      pool.liquidity_usd,
      pool.volume_24h_usd,
      pool.heat_score,
      pool.volatility_score,
      pool.age_hours,
      sql_quote(pool.created_at),
      sql_quote(pool.updated_at)
    ))
  end
end

local function insert_token_safety(con, safety_rows)
  for _, row in ipairs(safety_rows) do
    con:query(string.format(
      "INSERT INTO token_safety (token_address, safety_score, holder_count, risk_level, flags_json, updated_at) VALUES (%s, %.4f, %d, %s, %s, %s)",
      sql_quote(row.token_address),
      row.safety_score,
      row.holder_count,
      sql_quote(row.risk_level),
      sql_quote(row.flags_json),
      sql_quote(row.updated_at)
    ))
  end
end

function M.seed(con, cfg)
  local imported_catalog
  if cfg.catalog_path and cfg.catalog_path ~= "" then
    imported_catalog = external_catalog.load(cfg.catalog_path)
  end

  local raw_tokens = build_static_tokens()
  local imported_tokens = imported_catalog and normalize_imported_tokens(imported_catalog.tokens) or nil
  local imported_pools = imported_catalog and normalize_imported_pools(imported_catalog.pools) or nil
  local tokens = finalize_token_records(raw_tokens, cfg, imported_tokens)
  local pools = build_merged_pools(tokens, cfg, imported_pools)
  local safety_rows = build_token_safety(tokens, pools)

  con:query("DELETE FROM token_safety")
  con:query("DELETE FROM pools")
  con:query("DELETE FROM tokens")

  insert_tokens(con, tokens)
  insert_pools(con, pools)
  insert_token_safety(con, safety_rows)

  return {
    tokens = tokens,
    pools = pools,
    token_safety = safety_rows,
  }
end

return M
