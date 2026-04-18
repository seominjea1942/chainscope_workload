local dataset_guardrails = require("dataset_guardrails")
local error_render = require("error_render")
local random = require("random")
local reference = require("reference")
local synthetic_identity = require("synthetic_identity")
local sql_util = require("sql_util")
local epoch = require("epoch")
local sharding = require("sharding")

local M = {}

local sql_quote = sql_util.quote

local function stable_hash(text)
  local hash = 0
  for index = 1, #text do
    hash = (hash * 131 + text:byte(index)) % 2147483647
  end
  return hash
end

local function effective_run_id(cfg)
  if cfg.run_id and cfg.run_id ~= "" then
    return cfg.run_id
  end
  return string.format("%s-%s", cfg.profile or "run", cfg.phase or "shard-prepare")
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

local function pool_numeric_id(pool)
  if pool.numeric_seed ~= nil then
    return tonumber(pool.numeric_seed) or 1
  end
  return tonumber(tostring(pool.address):match("(%d+)$")) or 1
end

local function pool_volatility_hint(pool)
  if pool.volatility_hint ~= nil then
    return tonumber(pool.volatility_hint) or 0.2
  end
  return clamp(math.abs(tonumber(pool.price_change_24h) or 0) / 100.0, 0.12, 0.95)
end

local function pool_activity_hint(pool)
  if pool.heat_score ~= nil then
    return tonumber(pool.heat_score) or 0.3
  end

  local liquidity = math.max(1000.0, tonumber(pool.liquidity_usd) or 1000.0)
  local volume = math.max(100.0, tonumber(pool.volume_24h) or 100.0)
  return clamp(0.15 + ((volume / liquidity) * 1.1), 0.15, 1.45)
end

local function candle_count(cfg)
  local interval_seconds = math.max(60, cfg.candle_interval_min * 60)
  return math.max(1, math.floor((cfg.history_hours * 3600) / interval_seconds))
end

local function aligned_end_epoch(cfg)
  local interval_seconds = cfg.candle_interval_min * 60
  if cfg.phase == "shard-prepare" then
    local seed_hash = stable_hash(string.format(
      "%s:%d:%d:%d",
      effective_run_id(cfg),
      tonumber(cfg.shard_id) or 0,
      tonumber(cfg.history_hours) or 0,
      tonumber(cfg.candle_interval_min) or 0
    ))
    local fixed_epoch = 1700000000 + (seed_hash % (86400 * 30))
    return fixed_epoch - (fixed_epoch % interval_seconds)
  end
  local end_epoch = os.time()
  return end_epoch - (end_epoch % interval_seconds)
end

local function history_window(cfg, end_epoch)
  local interval_seconds = cfg.candle_interval_min * 60
  local total = candle_count(cfg)
  return end_epoch - (total * interval_seconds), interval_seconds, total
end

local function price_shape(pool, progress, step_index)
  local pool_id = pool_numeric_id(pool)
  local base_price = dataset_guardrails.normalize_price_usd(pool.price_usd, 1.0)
  local amplitude = clamp(0.003 + pool_volatility_hint(pool) * 0.045, 0.003, 0.06)
  local normalized_progress = clamp(progress, 0, 1)
  local damping = 1 - normalized_progress
  local wave = math.sin(((pool_id * 13) + (step_index * 7)) * 0.31)
  local close_price = base_price * (1 + (wave * amplitude * damping))
  local span = clamp(amplitude * (0.8 + math.abs(wave) * 0.6), 0.0025, 0.08)
  local volume_multiplier = 0.65 + (((pool_id + step_index) % 9) * 0.08)
  return close_price, span, volume_multiplier
end

local function build_candles_for_pool(pool, cfg, end_epoch)
  local candles = {}
  local start_epoch, interval_seconds, total = history_window(cfg, end_epoch)
  local base_price = tonumber(pool.price_usd) or 1.0
  local base_volume = math.max(100.0, tonumber(pool.volume_24h) or 1000.0)
  local intervals_per_day = math.max(1, math.floor(1440 / cfg.candle_interval_min))
  local previous_close = base_price

  for index = 1, total do
    local progress = total == 1 and 1 or ((index - 1) / (total - 1))
    local close_price, span, volume_multiplier = price_shape(pool, progress, index)
    local open_price = previous_close
    local high_price = math.max(open_price, close_price) * (1 + span)
    local low_price = math.min(open_price, close_price) * math.max(0.05, 1 - span)
    local candle_start = start_epoch + ((index - 1) * interval_seconds)

    candles[#candles + 1] = {
      pool_address = pool.address,
      timestamp = epoch.seconds_to_ms(candle_start),
      open = open_price,
      high = high_price,
      low = low_price,
      close = close_price,
      volume = (base_volume / intervals_per_day) * volume_multiplier,
    }

    previous_close = close_price
  end

  return candles
end

local function flush_batch(con, batch)
  if #batch == 0 then
    return
  end

  con:query(
    "INSERT INTO price_history " ..
      "(generation_key, pool_address, timestamp, open, high, low, close, volume) VALUES " ..
      table.concat(batch, ",") ..
      " ON DUPLICATE KEY UPDATE " ..
      "open=VALUES(open), high=VALUES(high), low=VALUES(low), close=VALUES(close), volume=VALUES(volume)"
  )
end

local function synthetic_variation_seed(cfg)
  local configured_seed = tonumber(cfg.seed) or 0
  if configured_seed > 0 then
    return configured_seed
  end

  if cfg._synthetic_variation_seed == nil then
    cfg._synthetic_variation_seed = os.time() + math.floor(os.clock() * 1000000)
  end

  return cfg._synthetic_variation_seed
end

local function wallet_identity_salt(cfg)
  return string.format("wallet:%s", tostring(synthetic_variation_seed(cfg)))
end

local function make_wallet_address(index, cfg)
  return synthetic_identity.wallet_address(index, wallet_identity_salt(cfg))
end

local function wallet_buy_bias(persona, index, cfg)
  local base_bias = 0.50
  if persona == "whale" then
    base_bias = 0.57
  elseif persona == "smart_money" then
    base_bias = 0.60
  elseif persona == "active_trader" then
    base_bias = 0.53
  elseif persona == "bot" then
    base_bias = 0.49
  end

  local jitter_seed = stable_hash(string.format("%s:%d:%s", wallet_identity_salt(cfg), index, persona))
  local jitter_rng = random.new(math.max(jitter_seed, 1))
  return clamp(base_bias + ((jitter_rng:uniform() - 0.5) * 0.18), 0.18, 0.82)
end

local function pick_trade_side(rng, wallet, pool, progress)
  local pool_bias = clamp((tonumber(pool.price_change_24h) or 0) / 260.0, -0.16, 0.16)
  local recency_bias = clamp((tonumber(progress) or 0.5) - 0.5, -0.08, 0.08)
  local noise = (rng:uniform() - 0.5) * 0.10
  local buy_threshold = clamp((tonumber(wallet.buy_bias) or 0.5) + pool_bias + recency_bias + noise, 0.08, 0.92)
  return rng:uniform() < buy_threshold and "buy" or "sell"
end

local function wallet_layout(cfg)
  local wallet_count = math.max(10, cfg.wallet_count or 10)
  local whale_limit = math.max(1, math.floor(wallet_count * cfg.whale_wallet_ratio))
  local bot_limit = whale_limit + math.max(1, math.floor(wallet_count * cfg.bot_wallet_ratio))
  local smart_limit = math.max(bot_limit + 1, math.floor(wallet_count * 0.20))
  local active_limit = math.max(smart_limit + 1, math.floor(wallet_count * 0.45))

  return {
    wallet_count = wallet_count,
    whale_limit = whale_limit,
    bot_limit = bot_limit,
    smart_limit = smart_limit,
    active_limit = active_limit,
  }
end

local function wallet_profile(index, layout)
  local persona
  local activity_weight
  local size_multiplier
  local rank_factor = 1 / (1 + ((index - 1) * 0.035))

  if index <= layout.whale_limit then
    persona = "whale"
    activity_weight = 1.35 * rank_factor
    size_multiplier = 18.0
  elseif index <= layout.bot_limit then
    persona = "bot"
    activity_weight = 3.40 * rank_factor
    size_multiplier = 0.85
  elseif index <= layout.smart_limit then
    persona = "smart_money"
    activity_weight = 1.80 * rank_factor
    size_multiplier = 4.50
  elseif index <= layout.active_limit then
    persona = "active_trader"
    activity_weight = 2.40 * rank_factor
    size_multiplier = 1.75
  else
    persona = "retail"
    activity_weight = 1.00 * rank_factor
    size_multiplier = 0.70
  end

  return {
    persona = persona,
    activity_weight = activity_weight,
    size_multiplier = size_multiplier,
  }
end

local function build_wallet(index, cfg, layout)
  local profile = wallet_profile(index, layout)
  return {
    address = make_wallet_address(index, cfg),
    persona = profile.persona,
    activity_weight = profile.activity_weight,
    size_multiplier = profile.size_multiplier,
    buy_bias = wallet_buy_bias(profile.persona, index, cfg),
  }
end

local function build_wallets(cfg, layout)
  local resolved_layout = layout or wallet_layout(cfg)
  local wallets = {}

  for index = 1, resolved_layout.wallet_count do
    wallets[#wallets + 1] = build_wallet(index, cfg, resolved_layout)
  end

  return wallets
end

local function build_weighted_wallet_index_picker(layout)
  local cumulative = {}
  local total = 0

  for index = 1, layout.wallet_count do
    total = total + wallet_profile(index, layout).activity_weight
    cumulative[index] = total
  end

  return function(rng)
    local target = rng:uniform() * total
    return random.find_weighted_index(cumulative, target, total)
  end
end

local function is_retryable_checkpoint_error(err)
  local message = error_render.render(err, "checkpoint error")
  if string.find(message, "2013", 1, true) ~= nil and
      string.find(message, "Lost connection to MySQL server during query", 1, true) ~= nil then
    return true
  end

  return string.find(message, "9004", 1, true) ~= nil and
    string.find(message, "Resolve lock timeout", 1, true) ~= nil
end

local function render_checkpoint_error(err)
  return error_render.render(err, "checkpoint error")
end

local function sample_trade_usd_value(rng, wallet, pool)
  local liquidity_usd = math.max(1000.0, tonumber(pool.liquidity_usd) or 1000.0)
  local activity_score = math.max(0.2, pool_activity_hint(pool))
  local base_value = 80 + (rng:uniform() * 240)
  local liquidity_cap = liquidity_usd * 0.02

  if wallet.persona == "whale" then
    base_value = 6000 + (rng:uniform() * 24000)
  elseif wallet.persona == "smart_money" then
    base_value = 900 + (rng:uniform() * 4200)
  elseif wallet.persona == "active_trader" then
    base_value = 180 + (rng:uniform() * 950)
  elseif wallet.persona == "bot" then
    base_value = 60 + (rng:uniform() * 280)
  end

  return clamp(base_value * (0.85 + (activity_score * 0.35)), 25, math.max(250, liquidity_cap))
end

local function flush_swap_batch(con, batch)
  if #batch == 0 then
    return
  end

  con:query(
    "INSERT INTO swap_transactions " ..
      "(generation_key, signature, timestamp, pool_address, dex, side, base_amount, quote_amount, usd_value, trader_wallet) VALUES " ..
      table.concat(batch, ",")
  )
end

local function assign_generation_metadata(pools, cfg)
  local shard_count = math.max(1, tonumber(cfg.shard_count) or 1)

  for _, pool in ipairs(pools or {}) do
    if pool.home_shard == nil then
      pool.home_shard = sharding.pool_home_shard(pool.address, shard_count)
    end
  end

  return pools
end

local function pools_for_generation(pools, cfg)
  local ranked = assign_generation_metadata(pools, cfg)
  if cfg.phase == "shard-prepare" then
    return sharding.filter_owned_pools(ranked, cfg)
  end
  return ranked
end

local function expected_swaps_for_shard(cfg)
  if cfg.phase ~= "shard-prepare" then
    return math.max(0, tonumber(cfg.swap_count) or 0)
  end

  local shard_count = math.max(1, tonumber(cfg.shard_count) or 1)
  local swap_count = math.max(0, tonumber(cfg.swap_count) or 0)
  local base = math.floor(swap_count / shard_count)
  local remainder = swap_count % shard_count
  local shard_id = tonumber(cfg.shard_id) or 0
  if shard_id < remainder then
    return base + 1
  end
  return base
end

local function make_generation_key(kind, cfg, pool_address, sequence_or_timestamp)
  return string.format(
    "%s:%s:%d:%s:%s",
    kind,
    effective_run_id(cfg),
    tonumber(cfg.shard_id) or 0,
    tostring(pool_address),
    tostring(sequence_or_timestamp)
  )
end

local function make_swap_signature(cfg, index)
  local shard_id = tonumber(cfg.shard_id) or 0
  return synthetic_identity.transaction_signature(
    "swap",
    string.format("%s:%d:%d", effective_run_id(cfg), shard_id, index)
  )
end

function M.seed_price_history(con, pools, cfg)
  local inserted = 0
  local batch = {}
  local end_epoch = aligned_end_epoch(cfg)
  local target_pools = pools_for_generation(pools, cfg)

  if #target_pools == 0 then
    return 0
  end

  for _, pool in ipairs(target_pools) do
    local candles = build_candles_for_pool(pool, cfg, end_epoch)
    for _, candle in ipairs(candles) do
      local generation_key = make_generation_key("ph", cfg, candle.pool_address, candle.timestamp)
      batch[#batch + 1] = string.format(
        "(%s, %s, %d, %.10f, %.10f, %.10f, %.10f, %.2f)",
        sql_quote(generation_key),
        sql_quote(candle.pool_address),
        candle.timestamp,
        candle.open,
        candle.high,
        candle.low,
        candle.close,
        candle.volume
      )
      inserted = inserted + 1

      if #batch >= cfg.insert_batch_size then
        flush_batch(con, batch)
        batch = {}
      end
    end
  end

  flush_batch(con, batch)
  return inserted
end

function M.plan_swap_batch(pools, cfg)
  local batch = {}
  local signatures = {}
  local seed = (tonumber(cfg.seed) or 0) + ((tonumber(cfg.shard_id) or 0) * 104729)
  local resume_index = math.max(1, tonumber(cfg._swap_resume_index) or 1)
  local resume_rng_state = tonumber(cfg._swap_resume_rng_state) or 0
  local rng
  if resume_rng_state > 0 then
    rng = random.new(resume_rng_state)
  else
    assert(
      resume_index == 1,
      string.format(
        "swap checkpoint missing rng_state for run-id=%s shard=%d resume_index=%d",
        tostring(cfg.run_id),
        tonumber(cfg.shard_id) or 0,
        resume_index
      )
    )
    rng = random.new(seed)
  end
  local target_pools = pools_for_generation(pools, cfg)

  if #target_pools == 0 then
    return {
      rows = batch,
      signatures = signatures,
      count = 0,
      next_rng_state = tonumber(rng.state) or 0,
      next_swap_index = resume_index,
    }
  end

  local pool_picker = random.build_weighted_picker(target_pools, function(pool)
    return math.max(0.1, pool_activity_hint(pool)) * (1 + ((tonumber(pool.volume_24h) or 0) / 500000.0))
  end)
  local layout = wallet_layout(cfg)
  local coverage_limit = math.min(layout.wallet_count, math.max(0, tonumber(cfg.swap_count) or 0))
  local wallet_index_picker

  local function ensure_wallet_index_picker()
    if wallet_index_picker then
      return wallet_index_picker
    end

    wallet_index_picker = build_weighted_wallet_index_picker(layout)
    return wallet_index_picker
  end
  local end_epoch = aligned_end_epoch(cfg)
  local start_epoch, _, total_candles = history_window(cfg, end_epoch)
  local history_span = math.max(1, end_epoch - start_epoch)
  local target_swaps = expected_swaps_for_shard(cfg)
  local end_index = math.min(target_swaps, tonumber(cfg._swap_end_index) or target_swaps)

  if resume_index > target_swaps or resume_index > end_index then
    return {
      rows = batch,
      signatures = signatures,
      count = 0,
      next_rng_state = tonumber(rng.state) or 0,
      next_swap_index = resume_index,
    }
  end

  for index = resume_index, end_index do
    local pool = pool_picker(rng)
    local wallet
    if index <= coverage_limit then
      wallet = build_wallet(index, cfg, layout)
    else
      wallet = build_wallet(ensure_wallet_index_picker()(rng), cfg, layout)
    end
    local progress = rng:uniform()
    local side = pick_trade_side(rng, wallet, pool, progress)
    local candle_index = math.max(1, math.min(total_candles, math.floor(progress * math.max(1, total_candles - 1)) + 1))
    local price_usd = price_shape(pool, progress, candle_index)
    local usd_value = sample_trade_usd_value(rng, wallet, pool)
    local fee_multiplier = 0.997
    local base_amount
    local quote_amount
    local block_epoch = epoch.seconds_to_ms(start_epoch + math.floor(progress * history_span))

    if side == "buy" then
      quote_amount = usd_value
      base_amount = (usd_value / math.max(price_usd, 0.00000001)) * fee_multiplier
    else
      base_amount = usd_value / math.max(price_usd, 0.00000001)
      quote_amount = usd_value * fee_multiplier
    end

    base_amount = dataset_guardrails.normalize_swap_amount(base_amount)
    quote_amount = dataset_guardrails.normalize_swap_amount(quote_amount)

    local signature = make_swap_signature(cfg, index)
    local generation_key = make_generation_key("sw", cfg, pool.address, index)
    batch[#batch + 1] = string.format(
      "(%s, %s, %d, %s, %s, %s, %.10f, %.10f, %.2f, %s)",
      sql_quote(generation_key),
      sql_quote(signature),
      block_epoch,
      sql_quote(pool.address),
      sql_quote(pool.dex or reference.dex_names[1]),
      sql_quote(side),
      base_amount,
      quote_amount,
      usd_value,
      sql_quote(wallet.address)
    )
    signatures[#signatures + 1] = signature
  end

  return {
    rows = batch,
    signatures = signatures,
    count = #batch,
    next_rng_state = tonumber(rng.state) or 0,
    next_swap_index = end_index + 1,
  }
end

function M.seed_swaps(con, pools, cfg)
  local inserted = 0
  local batch = {}
  local seed = (tonumber(cfg.seed) or 0) + ((tonumber(cfg.shard_id) or 0) * 104729)
  local resume_index = math.max(1, tonumber(cfg._swap_resume_index) or 1)
  local resume_rng_state = tonumber(cfg._swap_resume_rng_state) or 0
  local checkpoint_callback = cfg._swap_checkpoint_callback
  local last_checkpoint_index
  local last_checkpoint_rng_state
  local rng
  if resume_rng_state > 0 then
    rng = random.new(resume_rng_state)
  else
    assert(
      resume_index == 1,
      string.format(
        "swap checkpoint missing rng_state for run-id=%s shard=%d resume_index=%d",
        tostring(cfg.run_id),
        tonumber(cfg.shard_id) or 0,
        resume_index
      )
    )
    rng = random.new(seed)
  end
  local target_pools = pools_for_generation(pools, cfg)

  if #target_pools == 0 then
    return 0, tonumber(rng.state) or 0, resume_index
  end

  local pool_picker = random.build_weighted_picker(target_pools, function(pool)
    return math.max(0.1, pool_activity_hint(pool)) * (1 + ((tonumber(pool.volume_24h) or 0) / 500000.0))
  end)
  local layout = wallet_layout(cfg)
  local coverage_limit = math.min(layout.wallet_count, math.max(0, tonumber(cfg.swap_count) or 0))
  local wallet_index_picker

  local function ensure_wallet_index_picker()
    if wallet_index_picker then
      return wallet_index_picker
    end

    wallet_index_picker = build_weighted_wallet_index_picker(layout)
    return wallet_index_picker
  end
  local end_epoch = aligned_end_epoch(cfg)
  local start_epoch, _, total_candles = history_window(cfg, end_epoch)
  local history_span = math.max(1, end_epoch - start_epoch)
  local target_swaps = expected_swaps_for_shard(cfg)
  if cfg._swap_end_index ~= nil then
    local plan = M.plan_swap_batch(pools, cfg)
    if plan.count == 0 then
      return 0, plan.next_rng_state, plan.next_swap_index
    end

    flush_swap_batch(con, plan.rows)
    if checkpoint_callback then
      local ok, err = pcall(checkpoint_callback, plan.next_swap_index, plan.next_rng_state)
      if not ok then
        local rendered_error = render_checkpoint_error(err)
        local label = is_retryable_checkpoint_error(rendered_error) and "retryable" or "checkpoint"
        io.stderr:write(string.format(
          "WARN: ignored %s swap checkpoint failure for run-id=%s shard=%d next_swap_index=%d: %s\n",
          label,
          tostring(cfg.run_id),
          tonumber(cfg.shard_id) or 0,
          tonumber(plan.next_swap_index) or 0,
          rendered_error
        ))
      end
    end
    return plan.count, plan.next_rng_state, plan.next_swap_index
  end

  local function save_checkpoint(next_swap_index)
    if not checkpoint_callback then
      return
    end

    local current_rng_state = tonumber(rng.state) or 0
    if last_checkpoint_index == next_swap_index and last_checkpoint_rng_state == current_rng_state then
      return
    end

    local ok, err = pcall(checkpoint_callback, next_swap_index, current_rng_state)
    if not ok then
      local rendered_error = render_checkpoint_error(err)
      local label = is_retryable_checkpoint_error(rendered_error) and "retryable" or "checkpoint"
      io.stderr:write(string.format(
        "WARN: ignored %s swap checkpoint failure for run-id=%s shard=%d next_swap_index=%d: %s\n",
        label,
        tostring(cfg.run_id),
        tonumber(cfg.shard_id) or 0,
        tonumber(next_swap_index) or 0,
        rendered_error
      ))
      return
    end
    last_checkpoint_index = next_swap_index
    last_checkpoint_rng_state = current_rng_state
  end

  if resume_index > target_swaps then
    return 0, tonumber(rng.state) or 0, resume_index
  end

  for index = resume_index, target_swaps do
    local pool = pool_picker(rng)
    local wallet
    if index <= coverage_limit then
      wallet = build_wallet(index, cfg, layout)
    else
      wallet = build_wallet(ensure_wallet_index_picker()(rng), cfg, layout)
    end
    local progress = rng:uniform()
    local side = pick_trade_side(rng, wallet, pool, progress)
    local candle_index = math.max(1, math.min(total_candles, math.floor(progress * math.max(1, total_candles - 1)) + 1))
    local price_usd = price_shape(pool, progress, candle_index)
    local usd_value = sample_trade_usd_value(rng, wallet, pool)
    local fee_multiplier = 0.997
    local base_amount
    local quote_amount
    local block_epoch = epoch.seconds_to_ms(start_epoch + math.floor(progress * history_span))

    if side == "buy" then
      quote_amount = usd_value
      base_amount = (usd_value / math.max(price_usd, 0.00000001)) * fee_multiplier
    else
      base_amount = usd_value / math.max(price_usd, 0.00000001)
      quote_amount = usd_value * fee_multiplier
    end

    base_amount = dataset_guardrails.normalize_swap_amount(base_amount)
    quote_amount = dataset_guardrails.normalize_swap_amount(quote_amount)

    local generation_key = make_generation_key("sw", cfg, pool.address, index)
    batch[#batch + 1] = string.format(
      "(%s, %s, %d, %s, %s, %s, %.10f, %.10f, %.2f, %s)",
      sql_quote(generation_key),
      sql_quote(make_swap_signature(cfg, index)),
      block_epoch,
      sql_quote(pool.address),
      sql_quote(pool.dex or reference.dex_names[1]),
      sql_quote(side),
      base_amount,
      quote_amount,
      usd_value,
      sql_quote(wallet.address)
    )
    inserted = inserted + 1

    if #batch >= cfg.insert_batch_size then
      flush_swap_batch(con, batch)
      save_checkpoint(index + 1)
      batch = {}
    end
  end

  flush_swap_batch(con, batch)
  save_checkpoint(target_swaps + 1)
  return inserted, tonumber(rng.state) or 0, target_swaps + 1
end

function M.count_existing_swap_signatures(con, signatures)
  if not signatures or #signatures == 0 then
    return 0
  end

  local total = 0
  local chunk_size = 500
  for start_index = 1, #signatures, chunk_size do
    local chunk = {}
    local end_index = math.min(#signatures, start_index + chunk_size - 1)
    for index = start_index, end_index do
      chunk[#chunk + 1] = sql_quote(signatures[index])
    end
    total = total + (tonumber(con:query_row(string.format(
      "SELECT COUNT(*) FROM swap_transactions WHERE signature IN (%s)",
      table.concat(chunk, ",")
    ))) or 0)
  end

  return total
end

local function build_live_pools(cfg)
  local pools = {}
  local hot_cutoff = math.max(1, math.floor(cfg.pool_count * cfg.hot_pool_ratio))
  local mid_cutoff = math.max(hot_cutoff + 1, math.floor(cfg.pool_count * 0.40))

  for index = 1, cfg.pool_count do
    local heat_base
    if index <= hot_cutoff then
      heat_base = 1.00 + (cfg.top_pool_volume_share * 0.55)
    elseif index <= mid_cutoff then
      heat_base = 0.70
    else
      heat_base = 0.38
    end

    local liquidity_usd = 60000 + (index * 12000)
    local volume_24h = liquidity_usd * (0.10 + (heat_base * 0.14))
    local dex = reference.dex_names[((index - 1) % #reference.dex_names) + 1]

    pools[#pools + 1] = {
      address = synthetic_identity.pool_address(index),
      dex = dataset_guardrails.normalize_dex_name(dex),
      price_usd = dataset_guardrails.normalize_price_usd(0.25 + (((index * 7) % 31) * 0.17)),
      liquidity_usd = dataset_guardrails.normalize_positive_metric(liquidity_usd, nil, dataset_guardrails.MIN_LIQUIDITY_USD),
      volume_24h = dataset_guardrails.normalize_positive_metric(volume_24h, nil, dataset_guardrails.MIN_VOLUME_24H_USD),
      price_change_24h = clamp((((index * 13) % 31) - 15) * (0.9 + heat_base), -45, 180),
      heat_score = clamp(heat_base + (((index * 5) % 11) * 0.035), 0.18, 1.45),
      volatility_hint = clamp(0.18 + (((index * 9) % 15) * 0.035), 0.18, 0.95),
      numeric_seed = index,
    }
  end

  return pools
end

local function recent_progress(rng)
  return clamp(0.88 + (rng:uniform() * 0.12), 0, 1)
end

local function sample_unique_pools(state, count)
  local selected = {}
  local pools = {}
  local attempts = 0
  local target = math.min(count, #state.pools)

  while #pools < target and attempts < (target * 6) do
    local pool = state.pool_picker(state.rng)
    if not selected[pool.address] then
      selected[pool.address] = true
      pools[#pools + 1] = pool
    end
    attempts = attempts + 1
  end

  return pools
end

local function select_active_pools(state, count)
  local pools = {}
  local target = math.min(math.max(0, tonumber(count) or 0), #state.pools)
  for index = 1, target do
    pools[#pools + 1] = state.pools[index]
  end
  return pools
end

local function select_active_pool_shard(state, total_count, shard_count, shard_index)
  local source = select_active_pools(state, total_count)
  if #source == 0 then
    return {}
  end

  local effective_shard_count = math.max(1, math.min(#source, math.max(1, tonumber(shard_count) or 1)))
  local effective_shard_index = (math.max(0, tonumber(shard_index) or 0)) % effective_shard_count
  local rows_per_shard = math.max(1, math.ceil(#source / effective_shard_count))
  local start_index = (effective_shard_index * rows_per_shard) + 1
  local end_index = math.min(#source, start_index + rows_per_shard - 1)
  local pools = {}

  for index = start_index, end_index do
    pools[#pools + 1] = source[index]
  end

  return pools
end

local function load_pools_from_db(con, cfg)
  local result = con:query(
    "SELECT address, dex, price_usd, liquidity_usd, volume_24h, price_change_24h, txns_24h_buys, txns_24h_sells " ..
    "FROM pools ORDER BY volume_24h DESC, liquidity_usd DESC, address ASC LIMIT " .. tostring(cfg.pool_count)
  )
  if not result then
    return nil
  end

  local pools = {}
  local nrows = result.nrows or 0
  for _ = 1, nrows do
    local row = result:fetch_row()
    if not row then
      break
    end

    local buys = tonumber(row[7]) or 0
    local sells = tonumber(row[8]) or 0
    pools[#pools + 1] = {
      address = row[1],
      dex = dataset_guardrails.normalize_dex_name(row[2], reference.dex_names[1]),
      price_usd = dataset_guardrails.normalize_price_usd(row[3], 0.01),
      liquidity_usd = dataset_guardrails.normalize_positive_metric(row[4], 60000, dataset_guardrails.MIN_LIQUIDITY_USD),
      volume_24h = dataset_guardrails.normalize_positive_metric(row[5], 6000, dataset_guardrails.MIN_VOLUME_24H_USD),
      price_change_24h = tonumber(row[6]) or 0,
      heat_score = clamp(0.15 + (((buys + sells) * 50) / math.max(1000.0, tonumber(row[4]) or 1000.0)), 0.15, 1.45),
      volatility_hint = clamp(math.abs(tonumber(row[6]) or 0) / 100.0, 0.12, 0.95),
    }
  end

  if #pools == 0 then
    return nil
  end

  return pools
end

function M.load_pools_for_prepare(con, cfg)
  local pools = load_pools_from_db(con, cfg)
  if not pools then
    return {}
  end
  assign_generation_metadata(pools, cfg)
  return pools
end

function M.build_live_state(cfg, thread_id, con)
  local pools
  if con then
    pools = load_pools_from_db(con, cfg)
  end
  if not pools then
    pools = build_live_pools(cfg)
  end

  local wallets = build_wallets(cfg)
  local effective_swap_batch = math.max(1, math.min(cfg.live_batch_size, 5))
  local effective_candle_batch = math.max(1, math.min(math.ceil(cfg.live_batch_size / 3), 4))

  return {
    cfg = cfg,
    rng = random.new((cfg.seed or 0) + ((thread_id or 0) * 7919)),
    pools = pools,
    wallets = wallets,
    pool_picker = random.build_weighted_picker(pools, function(pool, index)
      local hot_bonus = index <= math.max(1, math.floor(#pools * cfg.hot_pool_ratio)) and 1.35 or 0.80
      return math.max(0.1, pool_activity_hint(pool) * hot_bonus)
    end),
    wallet_picker = random.build_weighted_picker(wallets, function(wallet)
      return wallet.activity_weight
    end),
    session_id = string.format("%08x", math.floor(os.time() * 1000 + os.clock() * 1000000) % 0xFFFFFFFF),
    thread_id = thread_id or 0,
    tx_counter = 0,
    candle_counter = 0,
    event_counter = 0,
    swap_batch_size = effective_swap_batch,
    candle_batch_size = effective_candle_batch,
    derive_every = math.max(8, math.floor(40 / effective_swap_batch)),
    is_coordinator = (thread_id or 0) == 0,
  }
end

function M.assert_live_ready(con)
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM pools")) or 0) > 0, "pools table is empty; run prepare_full.lua first")
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM tokens")) or 0) > 0, "tokens table is empty; run prepare_full.lua first")
end

function M.append_recent_swaps(con, cfg, state)
  local batch = {}
  local now = os.time()

  for _ = 1, state.swap_batch_size do
    local pool = state.pool_picker(state.rng)
    local wallet = state.wallet_picker(state.rng)
    local progress = recent_progress(state.rng)
    local side = pick_trade_side(state.rng, wallet, pool, progress)
    local price_usd = price_shape(pool, progress, state.tx_counter + 1)
    local usd_value = sample_trade_usd_value(state.rng, wallet, pool)
    local fee_multiplier = 0.997
    local base_amount
    local quote_amount
    local block_epoch = epoch.seconds_to_ms(now - state.rng:integer(0, math.max(1, (cfg.candle_interval_min * 60) - 1)))

    if side == "buy" then
      quote_amount = usd_value
      base_amount = (usd_value / math.max(price_usd, 0.00000001)) * fee_multiplier
    else
      base_amount = usd_value / math.max(price_usd, 0.00000001)
      quote_amount = usd_value * fee_multiplier
    end

    base_amount = dataset_guardrails.normalize_swap_amount(base_amount)
    quote_amount = dataset_guardrails.normalize_swap_amount(quote_amount)

    state.tx_counter = state.tx_counter + 1
    local generation_key = string.format("live:%s:%d:%d", state.session_id, state.thread_id, state.tx_counter)
    local signature = synthetic_identity.transaction_signature(
      "live",
      string.format("%s:%d:%d:%d", state.session_id, state.thread_id, now, state.tx_counter)
    )
    batch[#batch + 1] = string.format(
      "(%s, %s, %d, %s, %s, %s, %.10f, %.10f, %.2f, %s)",
      sql_quote(generation_key),
      sql_quote(signature),
      block_epoch,
      sql_quote(pool.address),
      sql_quote(pool.dex or reference.dex_names[1]),
      sql_quote(side),
      base_amount,
      quote_amount,
      usd_value,
      sql_quote(wallet.address)
    )
  end

  flush_swap_batch(con, batch)
  return #batch
end

local function append_recent_candles_for_pools(con, cfg, state, pools)
  local interval_seconds = math.max(60, cfg.candle_interval_min * 60)
  local candle_epoch = os.time()
  local candle_start_epoch = candle_epoch - (candle_epoch % interval_seconds)
  local candle_start_epoch_ms = epoch.seconds_to_ms(candle_start_epoch)
  local values = {}
  local addresses = {}

  for _, pool in ipairs(pools) do
    local progress = recent_progress(state.rng)
    local close_price, span, volume_multiplier = price_shape(pool, progress, state.candle_counter + 1)
    local open_price = close_price * (1 + ((state.rng:uniform() - 0.5) * 0.02))
    local high_price = math.max(open_price, close_price) * (1 + span)
    local low_price = math.min(open_price, close_price) * math.max(0.05, 1 - span)
    local intervals_per_day = math.max(1, math.floor(1440 / cfg.candle_interval_min))
    local volume = math.max(50.0, ((tonumber(pool.volume_24h) or 1000.0) / intervals_per_day) * volume_multiplier * 0.40)

    state.candle_counter = state.candle_counter + 1
    values[#values + 1] = string.format(
      "(%s, %d, %.10f, %.10f, %.10f, %.10f, %.2f)",
      sql_quote(pool.address),
      candle_start_epoch_ms,
      open_price,
      high_price,
      low_price,
      close_price,
      volume
    )
    addresses[#addresses + 1] = sql_quote(pool.address)
  end

  if #values == 0 then
    return 0
  end

  con:query(
    "DELETE FROM price_history WHERE timestamp = " .. tostring(candle_start_epoch_ms) ..
      " AND pool_address IN (" .. table.concat(addresses, ",") .. ")"
  )

  con:query(
    "INSERT INTO price_history " ..
      "(pool_address, timestamp, open, high, low, close, volume) VALUES " ..
      table.concat(values, ",")
  )

  return #values
end

function M.append_recent_candles(con, cfg, state, requested_pool_count)
  local target_pool_count = math.max(1, tonumber(requested_pool_count) or state.candle_batch_size)
  local pools
  if target_pool_count > state.candle_batch_size then
    pools = select_active_pools(state, target_pool_count)
  else
    pools = sample_unique_pools(state, target_pool_count)
  end

  return append_recent_candles_for_pools(con, cfg, state, pools)
end

function M.append_recent_candles_shard(con, cfg, state, total_pool_count, shard_count, shard_index)
  local pools = select_active_pool_shard(state, total_pool_count, shard_count, shard_index)
  return append_recent_candles_for_pools(con, cfg, state, pools)
end

return M
