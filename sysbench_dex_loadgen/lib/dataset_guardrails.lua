local M = {}

M.MIN_POOL_PRICE_USD = 0.0001
M.MAX_POOL_PRICE_USD = 500.0
M.MIN_LIQUIDITY_USD = 1000.0
M.MIN_VOLUME_24H_USD = 1200.0
M.MIN_VOLUME_6H_USD = 250.0
M.MIN_VOLUME_1H_USD = 80.0
M.MIN_VOLUME_5M_USD = 20.0
M.MIN_SWAP_ASSET_AMOUNT = 0.00000001

local dex_name_map = {
  raydium = "Raydium",
  meteora = "Meteora",
  orca = "Orca",
  pumpfun = "Pumpfun",
  pumpswap = "Pumpswap",
}

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function titleize_unknown_dex(value)
  local lowered = tostring(value):lower()
  return (lowered:gsub("^%l", string.upper))
end

function M.clamp(value, min_value, max_value)
  if value < min_value then
    return min_value
  end
  if value > max_value then
    return max_value
  end
  return value
end

function M.positive_number(value)
  local numeric = tonumber(value)
  if numeric == nil or numeric <= 0 then
    return nil
  end
  return numeric
end

function M.normalize_dex_name(value, fallback)
  local candidate = trim(value)
  if candidate == "" then
    candidate = trim(fallback)
  end
  if candidate == "" then
    return nil
  end

  local normalized_key = candidate:lower():gsub("[%s_%-]+", "")
  return dex_name_map[normalized_key] or titleize_unknown_dex(candidate)
end

function M.normalize_price_usd(value, fallback)
  local candidate = M.positive_number(value) or M.positive_number(fallback) or M.MIN_POOL_PRICE_USD
  return M.clamp(candidate, M.MIN_POOL_PRICE_USD, M.MAX_POOL_PRICE_USD)
end

function M.normalize_positive_metric(value, fallback, floor)
  local minimum = tonumber(floor) or 0
  local candidate = M.positive_number(value) or M.positive_number(fallback) or minimum
  if candidate < minimum then
    return minimum
  end
  return candidate
end

function M.derive_volume_6h(volume_24h)
  return math.max(M.MIN_VOLUME_6H_USD, (tonumber(volume_24h) or 0) * 0.43)
end

function M.derive_volume_1h(volume_24h)
  return math.max(M.MIN_VOLUME_1H_USD, (tonumber(volume_24h) or 0) * 0.11)
end

function M.derive_volume_5m(volume_24h)
  return math.max(M.MIN_VOLUME_5M_USD, (tonumber(volume_24h) or 0) * 0.018)
end

function M.apply_pool_record_guardrails(record, fallback)
  local baseline = fallback or {}
  local normalized_volume_24h = M.normalize_positive_metric(
    record.volume_24h,
    baseline.volume_24h,
    M.MIN_VOLUME_24H_USD
  )

  record.dex = M.normalize_dex_name(record.dex, baseline.dex)
  record.price_usd = M.normalize_price_usd(record.price_usd, baseline.price_usd)
  record.liquidity_usd = M.normalize_positive_metric(
    record.liquidity_usd,
    baseline.liquidity_usd,
    M.MIN_LIQUIDITY_USD
  )
  record.volume_24h = normalized_volume_24h
  record.volume_6h = M.normalize_positive_metric(
    record.volume_6h,
    baseline.volume_6h or M.derive_volume_6h(normalized_volume_24h),
    M.MIN_VOLUME_6H_USD
  )
  record.volume_1h = M.normalize_positive_metric(
    record.volume_1h,
    baseline.volume_1h or M.derive_volume_1h(normalized_volume_24h),
    M.MIN_VOLUME_1H_USD
  )
  record.volume_5m = M.normalize_positive_metric(
    record.volume_5m,
    baseline.volume_5m or M.derive_volume_5m(normalized_volume_24h),
    M.MIN_VOLUME_5M_USD
  )

  return record
end

function M.normalize_swap_amount(value)
  return M.normalize_positive_metric(value, nil, M.MIN_SWAP_ASSET_AMOUNT)
end

return M
