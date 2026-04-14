local sql_util = require("sql_util")
local json = require("json")
local epoch = require("epoch")

local M = {}

local sql_quote = sql_util.quote
local sql_value = sql_util.value

local function read_file(path)
  local handle, err = io.open(path, "r")
  if not handle then
    error(err)
  end
  local contents = handle:read("*a")
  handle:close()
  return contents
end

local function write_file(path, contents)
  local handle, err = io.open(path, "w")
  if not handle then
    error(err)
  end
  handle:write(contents)
  handle:close()
end

local function shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function json_string(value)
  if value == nil then
    return "null"
  end

  value = tostring(value)
  value = value:gsub("\\", "\\\\")
  value = value:gsub("\"", "\\\"")
  value = value:gsub("\b", "\\b")
  value = value:gsub("\f", "\\f")
  value = value:gsub("\n", "\\n")
  value = value:gsub("\r", "\\r")
  value = value:gsub("\t", "\\t")
  return "\"" .. value .. "\""
end

local function stable_hash(text)
  local hash = 146959810
  for index = 1, #text do
    hash = (hash * 131 + text:byte(index)) % 2147483647
  end
  return hash
end

function M.embedding_literal(dim, seed)
  local values = {}
  local base = tonumber(seed) or stable_hash(tostring(seed or "0"))
  for index = 1, dim do
    local angle = (base * 0.00013) + (index * 0.071)
    local value = math.sin(angle) * math.cos(angle * 0.37)
    values[index] = string.format("%.6f", value)
  end
  return "[" .. table.concat(values, ",") .. "]"
end

local sorted_copy = sql_util.sorted_copy

local function fallback_epoch_ms(ctx)
  local resolved = math.max(
    tonumber((ctx or {}).price_history_latest_timestamp) or 0,
    tonumber((ctx or {}).swap_latest_timestamp) or 0,
    tonumber((ctx or {}).reference_timestamp) or 0
  )
  if resolved > 0 then
    return resolved
  end
  return epoch.seconds_to_ms(os.time()) or 0
end

local function resolve_static_batch_size(ctx)
  local requested = math.floor(tonumber((ctx or {}).insert_batch_size) or 500)
  if requested < 1 then
    requested = 1
  end
  if requested > 1000 then
    requested = 1000
  end
  return requested
end

local function token_seed(token, index)
  return stable_hash(string.format("%s:%s:%s:%s", token.address or index, token.symbol or "", token.name or "", index))
end

local function pool_seed(pool, index)
  return stable_hash(string.format(
    "%s:%s:%s:%s:%s:%s",
    pool.address or index,
    pool.dex or "",
    pool.token_base_symbol or "",
    pool.token_quote_symbol or "",
    tostring(pool.volume_24h or 0),
    tostring(pool.price_change_24h or 0)
  ))
end

local function history_by_pool(price_history)
  local grouped = {}
  for _, candle in ipairs(price_history or {}) do
    local bucket = grouped[candle.pool_address]
    if not bucket then
      bucket = {}
      grouped[candle.pool_address] = bucket
    end
    bucket[#bucket + 1] = candle
  end

  for _, candles in pairs(grouped) do
    table.sort(candles, function(left, right)
      return (epoch.normalize_epoch_ms(left.timestamp) or 0) < (epoch.normalize_epoch_ms(right.timestamp) or 0)
    end)
  end

  return grouped
end

local function summary_by_pool(price_history_summary)
  local grouped = {}
  for _, summary in ipairs(price_history_summary or {}) do
    grouped[summary.pool_address] = summary
  end
  return grouped
end

local function average_step_change(candles)
  if #candles < 2 then
    return 0
  end

  local total = 0
  local count = 0
  for index = 2, #candles do
    local previous = tonumber(candles[index - 1].close) or tonumber(candles[index - 1].open) or 0
    local current = tonumber(candles[index].close) or tonumber(candles[index].open) or 0
    if previous ~= 0 then
      total = total + ((current - previous) / previous)
      count = count + 1
    end
  end

  return count > 0 and (total / count) or 0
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

function M.build_token_embeddings(tokens, cfg)
  local dim = tonumber((cfg or {}).token_embedding_dim) or 1536
  local rows = {}
  for index, token in ipairs(sorted_copy(tokens, "address")) do
    rows[#rows + 1] = {
      address = token.address,
      embedding = M.embedding_literal(dim, token_seed(token, index)),
    }
  end
  return rows
end

local function encode_tokens(tokens)
  local parts = {}
  for _, token in ipairs(sorted_copy(tokens, "address")) do
    parts[#parts + 1] = string.format(
      "{\"address\":%s,\"name\":%s,\"symbol\":%s}",
      json_string(token.address),
      json_string(token.name),
      json_string(token.symbol)
    )
  end
  return "[" .. table.concat(parts, ",") .. "]"
end

local function provider_helper_path(cfg)
  local root = assert((cfg or {}).root, "vector_tables provider mode requires ctx.root")
  return root .. "tools/generate_token_embeddings.py"
end

local function build_provider_token_embeddings(tokens, cfg)
  local input_path = os.tmpname()
  local output_path = os.tmpname()
  local helper = provider_helper_path(cfg)
  local dim = tonumber((cfg or {}).token_embedding_dim) or 1536
  local batch_size = tonumber((cfg or {}).embedding_batch_size) or 64
  local model = tostring((cfg or {}).embedding_model or "text-embedding-3-small")

  write_file(input_path, encode_tokens(tokens))

  local command = table.concat({
    "python3",
    shell_quote(helper),
    "--mode=provider",
    "--dim=" .. dim,
    "--batch-size=" .. batch_size,
    "--model=" .. shell_quote(model),
    "--input-file=" .. shell_quote(input_path),
    ">",
    shell_quote(output_path),
  }, " ")

  local ok = os.execute(command)
  if ok ~= true and ok ~= 0 then
    os.remove(input_path)
    os.remove(output_path)
    error("provider token embedding helper failed")
  end

  local decoded = json.decode(read_file(output_path))
  os.remove(input_path)
  os.remove(output_path)
  return decoded
end

local function resolve_token_embeddings(tokens, cfg)
  local mode = tostring((cfg or {}).token_embedding_mode or "synthetic")
  if mode == "off" then
    return {}
  end
  if mode == "provider" then
    return build_provider_token_embeddings(tokens, cfg)
  end
  return M.build_token_embeddings(tokens, cfg)
end

function M.build_pattern_embeddings(pools, cfg)
  local dim = tonumber((cfg or {}).pattern_embedding_dim) or 32
  local rows = {}
  for index, pool in ipairs(sorted_copy(pools, "address")) do
    local pair_name = string.format("%s/%s", pool.token_base_symbol or "BASE", pool.token_quote_symbol or "QUOTE")
    rows[#rows + 1] = {
      pool_address = pool.address,
      token_base_address = pool.token_base_address,
      token_base_symbol = pool.token_base_symbol,
      token_quote_symbol = pool.token_quote_symbol,
      pair_name = pair_name,
      dex = pool.dex or "unknown",
      chain = pool.chain or "solana",
      embedding = M.embedding_literal(dim, pool_seed(pool, index)),
      volume_24h = tonumber(pool.volume_24h) or 0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0,
      market_cap = tonumber(pool.market_cap) or 0,
      price_usd = tonumber(pool.price_usd) or 0,
      price_change_5m = tonumber(pool.price_change_5m) or 0,
      price_change_1h = tonumber(pool.price_change_1h) or 0,
      price_change_6h = tonumber(pool.price_change_6h) or 0,
      price_change_24h = tonumber(pool.price_change_24h) or 0,
    }
  end
  return rows
end

function M.build_pattern_shape_embeddings(pools, price_history, cfg)
  local dim = tonumber((cfg or {}).shape_embedding_dim) or 32
  local grouped = history_by_pool(price_history)
  local rows = {}

  for index, pool in ipairs(sorted_copy(pools, "address")) do
    local candles = grouped[pool.address] or {}
    local candle_count = #candles
    local latest = candles[candle_count] or {}
    local seed = stable_hash(string.format(
      "%s:%s:%s:%s:%s:%s",
      pool.address or index,
      tostring(candle_count),
      tostring(latest.close or pool.price_usd or 0),
      tostring(latest.volume or pool.volume_24h or 0),
      tostring(pool.price_change_24h or 0),
      tostring(volatility_score(candles))
    ))
    rows[#rows + 1] = {
      pool_address = pool.address,
      token_base_symbol = pool.token_base_symbol,
      token_quote_symbol = pool.token_quote_symbol,
      pair_name = string.format("%s/%s", pool.token_base_symbol or "BASE", pool.token_quote_symbol or "QUOTE"),
      dex = pool.dex or "unknown",
      embedding = M.embedding_literal(dim, seed),
      volume_24h = tonumber(pool.volume_24h) or 0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0,
      price_usd = tonumber(pool.price_usd) or 0,
      price_change_24h = tonumber(pool.price_change_24h) or 0,
      ohlcv_source = "sysbench",
      candle_count = candle_count,
      updated_at = candles[candle_count] and epoch.normalize_epoch_ms(candles[candle_count].timestamp) or 0,
    }
  end

  return rows
end

function M.build_pattern_shape_embeddings_from_summary(pools, price_history_summary, cfg)
  local dim = tonumber((cfg or {}).shape_embedding_dim) or 32
  local grouped = summary_by_pool(price_history_summary)
  local fallback_timestamp = fallback_epoch_ms(cfg)
  local rows = {}

  for index, pool in ipairs(sorted_copy(pools, "address")) do
    local summary = grouped[pool.address] or {}
    local candle_count = tonumber(summary.candle_count) or 0
    local latest_close = summary.latest_close
    local latest_volume = summary.latest_volume
    local seed = stable_hash(string.format(
      "%s:%s:%s:%s:%s:%s",
      pool.address or index,
      tostring(candle_count),
      tostring(latest_close or pool.price_usd or 0),
      tostring(latest_volume or pool.volume_24h or 0),
      tostring(pool.price_change_24h or 0),
      tostring(tonumber(summary.volatility) or 0)
    ))
    rows[#rows + 1] = {
      pool_address = pool.address,
      token_base_symbol = pool.token_base_symbol,
      token_quote_symbol = pool.token_quote_symbol,
      pair_name = string.format("%s/%s", pool.token_base_symbol or "BASE", pool.token_quote_symbol or "QUOTE"),
      dex = pool.dex or "unknown",
      embedding = M.embedding_literal(dim, seed),
      volume_24h = tonumber(pool.volume_24h) or 0,
      liquidity_usd = tonumber(pool.liquidity_usd) or 0,
      price_usd = tonumber(pool.price_usd) or 0,
      price_change_24h = tonumber(pool.price_change_24h) or 0,
      ohlcv_source = "sysbench",
      candle_count = candle_count,
      updated_at = candle_count > 0 and (tonumber(summary.latest_timestamp) or fallback_timestamp) or fallback_timestamp,
    }
  end

  return rows
end

local function insert_rows(con, table_name, columns, rows, timestamp_columns, batch_size)
  if #rows == 0 then
    return 0
  end

  for start_index = 1, #rows, batch_size do
    local stop_index = math.min(start_index + batch_size - 1, #rows)
    local values_sql = {}
    for index = start_index, stop_index do
      local row = rows[index]
      local parts = {}
      for _, column in ipairs(columns) do
        local value = row[column]
        if timestamp_columns and timestamp_columns[column] then
          value = epoch.epoch_ms_to_datetime(value)
        end
        parts[#parts + 1] = sql_value(value)
      end
      values_sql[#values_sql + 1] = "(" .. table.concat(parts, ", ") .. ")"
    end

    con:query(
      string.format(
        "INSERT INTO %s (%s) VALUES %s",
        table_name,
        table.concat(columns, ", "),
        table.concat(values_sql, ",")
      )
    )
  end

  return #rows
end

local function update_token_embeddings(con, rows, batch_size)
  if #rows == 0 then
    return 0
  end

  for start_index = 1, #rows, batch_size do
    local stop_index = math.min(start_index + batch_size - 1, #rows)
    local cases = {}
    local addresses = {}

    for index = start_index, stop_index do
      local row = rows[index]
      local address = sql_quote(row.address)
      cases[#cases + 1] = string.format("WHEN %s THEN %s", address, sql_quote(row.embedding))
      addresses[#addresses + 1] = address
    end

    con:query(string.format(
      "UPDATE tokens SET embedding = CASE address %s END WHERE address IN (%s)",
      table.concat(cases, " "),
      table.concat(addresses, ", ")
    ))
  end

  return #rows
end

function M.seed_static(con, ctx)
  ctx = ctx or {}
  local tokens = ctx.tokens or {}
  local pools = ctx.pools or {}
  local batch_size = resolve_static_batch_size(ctx)

  local token_embeddings = resolve_token_embeddings(tokens, ctx)
  local pattern_embeddings = M.build_pattern_embeddings(pools, ctx)

  con:query("DELETE FROM pattern_embeddings")

  local token_count = update_token_embeddings(con, token_embeddings, batch_size)

  local pattern_count = insert_rows(
    con,
    "pattern_embeddings",
    {"pool_address", "token_base_address", "token_base_symbol", "token_quote_symbol", "pair_name", "dex", "chain", "embedding", "volume_24h", "liquidity_usd", "market_cap", "price_usd", "price_change_5m", "price_change_1h", "price_change_6h", "price_change_24h"},
    pattern_embeddings,
    nil,
    batch_size
  )
  return {
    tokens = token_count,
    pattern_embeddings = pattern_count,
    pattern_shape_embeddings = 0,
  }
end

function M.seed_dynamic(con, ctx)
  ctx = ctx or {}
  local pools = ctx.pools or {}
  local batch_size = resolve_static_batch_size(ctx)
  local pattern_shape_embeddings

  if ctx.price_history_summary then
    pattern_shape_embeddings = M.build_pattern_shape_embeddings_from_summary(pools, ctx.price_history_summary, ctx)
  else
    local price_history = ctx.price_history or {}
    pattern_shape_embeddings = M.build_pattern_shape_embeddings(pools, price_history, ctx)
  end

  con:query("DELETE FROM pattern_shape_embeddings")

  local shape_count = insert_rows(
    con,
    "pattern_shape_embeddings",
    {"pool_address", "token_base_symbol", "token_quote_symbol", "pair_name", "dex", "embedding", "volume_24h", "liquidity_usd", "price_usd", "price_change_24h", "ohlcv_source", "candle_count", "updated_at"},
    pattern_shape_embeddings,
    {updated_at = true},
    batch_size
  )

  return {
    tokens = 0,
    pattern_embeddings = 0,
    pattern_shape_embeddings = shape_count,
  }
end

function M.seed(con, ctx)
  local static_counts = M.seed_static(con, ctx)
  local dynamic_counts = M.seed_dynamic(con, ctx)
  return {
    tokens = static_counts.tokens or 0,
    pattern_embeddings = static_counts.pattern_embeddings or 0,
    pattern_shape_embeddings = dynamic_counts.pattern_shape_embeddings or 0,
  }
end

return M
