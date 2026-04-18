local profiles = require("profiles")
local external_catalog = require("external_catalog")

local M = {}

local function ensure_json_encode_compat()
  local ok, json = pcall(require, "json")
  if not ok or type(json) ~= "table" or type(json.encode) == "function" then
    return
  end

  local function escape_string(value)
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

  local function is_array(tbl)
    local max_index = 0
    local count = 0
    for key, _ in pairs(tbl) do
      if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
        return false, 0
      end
      if key > max_index then
        max_index = key
      end
      count = count + 1
    end
    return max_index == count, max_index
  end

  local encode_value

  encode_value = function(value)
    local value_type = type(value)
    if value_type == "nil" then
      return "null"
    end

    if value_type == "boolean" or value_type == "number" then
      return tostring(value)
    end

    if value_type == "string" then
      return "\"" .. escape_string(value) .. "\""
    end

    if value_type == "table" then
      local array_like, max_index = is_array(value)
      if array_like then
        local parts = {}
        for index = 1, max_index do
          parts[#parts + 1] = encode_value(value[index])
        end
        return "[" .. table.concat(parts, ",") .. "]"
      end

      local keys = {}
      for key, _ in pairs(value) do
        keys[#keys + 1] = tostring(key)
      end
      table.sort(keys)

      local parts = {}
      for _, key in ipairs(keys) do
        parts[#parts + 1] = "\"" .. escape_string(key) .. "\":" .. encode_value(value[key])
      end
      return "{" .. table.concat(parts, ",") .. "}"
    end

    error("unsupported JSON value type: " .. value_type)
  end

  json.encode = function(value)
    return encode_value(value)
  end
end

ensure_json_encode_compat()

local option_definitions = {
  ["phase"] = {"Execution phase: bootstrap|shard-prepare|materialize", "bootstrap"},
  ["profile"] = {"Preset profile name", "tiny"},
  ["token-count"] = {"Token row target", 32},
  ["pool-count"] = {"Pool row target", 48},
  ["swap-count"] = {"Historical swap row target", 50000},
  ["wallet-count"] = {"Wallet profile row target", 5000},
  ["event-count"] = {"DeFi event row target", 1000},
  ["history-hours"] = {"Historical time window in hours", 720},
  ["candle-interval-min"] = {"Candle interval in minutes", 5},
  ["seed"] = {"Fixed random seed", 0},
  ["dry-run"] = {"Print resolved config only", false},
  ["schema-only"] = {"Create schema only and skip seeding", false},
  ["schema-mode"] = {"Schema mode: auto|live|portable", "auto"},
  ["token-embedding-mode"] = {"Token embedding mode: synthetic|provider|off", "synthetic"},
  ["embedding-model"] = {"Provider embedding model", "text-embedding-3-small"},
  ["embedding-batch-size"] = {"Provider embedding batch size", 64},
  ["catalog-path"] = {"External distilled catalog directory", ""},
  ["run-id"] = {"Prepare run identifier", ""},
  ["resume-from"] = {"Shard-prepare resume point: swaps", ""},
  ["shard-count"] = {"Total shard count", 1},
  ["shard-id"] = {"Current shard id", 0},
  ["insert-batch-size"] = {"Insert batch size", 500},
  ["swap-append-initial-batch-size"] = {"Initial append claim batch size", 10000},
  ["swap-append-min-batch-size"] = {"Minimum append claim batch size after retries", 1000},
  ["live-batch-size"] = {"Rows per live write batch", 100},
  ["live-swap-inserts-per-sec"] = {"Target live swap inserts per second", 8},
  ["live-swap-retention"] = {"Approximate swap row retention target", 10000000},
  ["live-swap-retention-slack"] = {"Allowed swap retention overflow before prune", 50000},
  ["live-swap-retention-delete-batch-size"] = {"Maximum rows deleted per retention prune", 50000},
  ["live-swap-retention-check-interval-sec"] = {"Seconds between swap retention checks", 60},
  ["live-candle-active-pool-count"] = {"Active pools refreshed each candle interval", 250},
  ["live-candle-refresh-interval-sec"] = {"Seconds between live candle refreshes", 300},
  ["live-candle-shard-interval-sec"] = {"Seconds between live candle shard refreshes", 300},
  ["live-pool-stats-refresh-interval-sec"] = {"Seconds between pool_stats_live refreshes", 30},
  ["live-pool-stats-shard-interval-sec"] = {"Seconds between pool_stats_live shard refreshes", 30},
  ["live-event-refresh-interval-sec"] = {"Seconds between live defi_events appends", 60},
  ["live-event-batch-min"] = {"Minimum live event rows per refresh", 5},
  ["live-event-batch-max"] = {"Maximum live event rows per refresh", 10},
  ["hot-pool-count"] = {"Number of hot pools", 200},
  ["warm-pool-count"] = {"Number of warm pools", 1200},
  ["emit-universe-manifest"] = {"Write universe manifest to disk", false},
  ["hot-pool-ratio"] = {"Hot pool ratio", 0.15},
  ["top-pool-volume-share"] = {"Top pool volume share", 0.6},
  ["new-pool-ratio"] = {"New pool ratio", 0.05},
  ["whale-wallet-ratio"] = {"Whale wallet ratio", 0.02},
  ["bot-wallet-ratio"] = {"Bot wallet ratio", 0.08},
  ["event-rate"] = {"Derived event rate", 0.05},
  ["spike-probability"] = {"Volatility spike probability", 0.02},
  ["write-ratio"] = {"Write ratio percentage 0-100", 70},
  ["read-pool-detail-weight"] = {"Pool detail read weight", 25},
  ["read-aggregation-weight"] = {"SQL aggregation read weight", 10},
  ["read-trending-weight"] = {"Screener read weight", 35},
  ["read-candles-weight"] = {"Candlestick history read weight", 20},
  ["read-search-weight"] = {"Search autocomplete read weight", 10},
  ["read-trending-mode"] = {"Trending query mode: light|heavy", "light"},
}

local positive_only_options = {
  ["token-count"] = true,
  ["pool-count"] = true,
  ["wallet-count"] = true,
  ["event-count"] = true,
  ["history-hours"] = true,
  ["candle-interval-min"] = true,
  ["shard-count"] = true,
  ["embedding-batch-size"] = true,
  ["insert-batch-size"] = true,
  ["swap-append-initial-batch-size"] = true,
  ["swap-append-min-batch-size"] = true,
  ["live-batch-size"] = true,
  ["live-swap-inserts-per-sec"] = true,
  ["live-swap-retention"] = true,
  ["live-swap-retention-slack"] = true,
  ["live-swap-retention-delete-batch-size"] = true,
  ["live-swap-retention-check-interval-sec"] = true,
  ["live-candle-active-pool-count"] = true,
  ["live-candle-refresh-interval-sec"] = true,
  ["live-candle-shard-interval-sec"] = true,
  ["live-pool-stats-refresh-interval-sec"] = true,
  ["live-pool-stats-shard-interval-sec"] = true,
  ["live-event-refresh-interval-sec"] = true,
  ["live-event-batch-min"] = true,
  ["live-event-batch-max"] = true,
  ["hot-pool-count"] = true,
  ["warm-pool-count"] = true,
}

local function shallow_copy(tbl)
  local out = {}
  for k, v in pairs(tbl or {}) do
    out[k] = v
  end
  return out
end

local function read_option(name)
  if not sysbench or not sysbench.opt then
    return nil
  end

  local normalized = name:gsub("%-", "_")
  local normalized_value = rawget(sysbench.opt, normalized)
  if normalized_value ~= nil then
    return normalized_value
  end

  return rawget(sysbench.opt, name)
end

local function parse_number(value)
  if value == nil or value == "" then
    return nil
  end

  return tonumber(value)
end

local function parse_boolean(value)
  if value == nil then
    return nil
  end

  if type(value) == "boolean" then
    return value
  end

  local normalized = tostring(value):lower()
  if normalized == "true" or normalized == "on" or normalized == "1" then
    return true
  end

  if normalized == "false" or normalized == "off" or normalized == "0" then
    return false
  end

  return nil
end

local function has_cli_override(name)
  if not sysbench or not sysbench.cmdline or type(sysbench.cmdline.argv) ~= "table" then
    return false
  end

  local prefix = "--" .. tostring(name) .. "="
  local flag = "--" .. tostring(name)
  for _, arg in ipairs(sysbench.cmdline.argv) do
    local text = tostring(arg)
    if text == flag or text:sub(1, #prefix) == prefix then
      return true
    end
  end

  return false
end

function M.prepare_options()
  return shallow_copy(option_definitions)
end

function M.live_options()
  return shallow_copy(option_definitions)
end

function M.resolve()
  local cfg = {}
  for option_name, definition in pairs(option_definitions) do
    local field_name = option_name:gsub("%-", "_")
    cfg[field_name] = definition[2]
  end

  local selected_profile = read_option("profile") or "tiny"
  local profile_cfg = profiles[selected_profile]
  assert(profile_cfg, string.format("unknown profile: %s", tostring(selected_profile)))

  for key, value in pairs(profile_cfg) do
    cfg[key] = value
  end
  cfg.profile = selected_profile

  local numeric_fields = {
    ["token-count"] = "token_count",
    ["pool-count"] = "pool_count",
    ["swap-count"] = "swap_count",
    ["wallet-count"] = "wallet_count",
    ["event-count"] = "event_count",
    ["history-hours"] = "history_hours",
    ["candle-interval-min"] = "candle_interval_min",
    ["shard-count"] = "shard_count",
    ["shard-id"] = "shard_id",
    ["seed"] = "seed",
    ["embedding-batch-size"] = "embedding_batch_size",
    ["insert-batch-size"] = "insert_batch_size",
    ["swap-append-initial-batch-size"] = "swap_append_initial_batch_size",
    ["swap-append-min-batch-size"] = "swap_append_min_batch_size",
    ["live-batch-size"] = "live_batch_size",
    ["live-swap-inserts-per-sec"] = "live_swap_inserts_per_sec",
    ["live-swap-retention"] = "live_swap_retention",
    ["live-swap-retention-slack"] = "live_swap_retention_slack",
    ["live-swap-retention-delete-batch-size"] = "live_swap_retention_delete_batch_size",
    ["live-swap-retention-check-interval-sec"] = "live_swap_retention_check_interval_sec",
    ["live-candle-active-pool-count"] = "live_candle_active_pool_count",
    ["live-candle-refresh-interval-sec"] = "live_candle_refresh_interval_sec",
    ["live-candle-shard-interval-sec"] = "live_candle_shard_interval_sec",
    ["live-pool-stats-refresh-interval-sec"] = "live_pool_stats_refresh_interval_sec",
    ["live-pool-stats-shard-interval-sec"] = "live_pool_stats_shard_interval_sec",
    ["live-event-refresh-interval-sec"] = "live_event_refresh_interval_sec",
    ["live-event-batch-min"] = "live_event_batch_min",
    ["live-event-batch-max"] = "live_event_batch_max",
    ["hot-pool-count"] = "hot_pool_count",
    ["warm-pool-count"] = "warm_pool_count",
    ["hot-pool-ratio"] = "hot_pool_ratio",
    ["top-pool-volume-share"] = "top_pool_volume_share",
    ["new-pool-ratio"] = "new_pool_ratio",
    ["whale-wallet-ratio"] = "whale_wallet_ratio",
    ["bot-wallet-ratio"] = "bot_wallet_ratio",
    ["event-rate"] = "event_rate",
    ["spike-probability"] = "spike_probability",
    ["read-pool-detail-weight"] = "read_pool_detail_weight",
    ["read-aggregation-weight"] = "read_aggregation_weight",
    ["read-trending-weight"] = "read_trending_weight",
    ["read-candles-weight"] = "read_candles_weight",
    ["read-search-weight"] = "read_search_weight",
    ["write-ratio"] = "write_ratio",
  }

  for option_name, field_name in pairs(numeric_fields) do
    if has_cli_override(option_name) then
      local value = parse_number(read_option(option_name))
      if not (value == 0 and positive_only_options[option_name]) then
        cfg[field_name] = value
      end
    end
  end

  local hot_pool_count_explicit = has_cli_override("hot-pool-count")
  local warm_pool_count_explicit = has_cli_override("warm-pool-count")

  if has_cli_override("dry-run") then
    local dry_run = parse_boolean(read_option("dry-run"))
    cfg.dry_run = dry_run
  end

  if has_cli_override("schema-only") then
    local schema_only = parse_boolean(read_option("schema-only"))
    cfg.schema_only = schema_only
  end

  if has_cli_override("schema-mode") then
    cfg.schema_mode = tostring(read_option("schema-mode"))
  end

  if has_cli_override("phase") then
    cfg.phase = tostring(read_option("phase"))
  end
  cfg.phase_explicit = has_cli_override("phase")

  if has_cli_override("token-embedding-mode") then
    cfg.token_embedding_mode = tostring(read_option("token-embedding-mode"))
  end

  if has_cli_override("embedding-model") then
    cfg.embedding_model = tostring(read_option("embedding-model"))
  end

  if has_cli_override("catalog-path") then
    cfg.catalog_path = tostring(read_option("catalog-path"))
  end

  if has_cli_override("run-id") then
    cfg.run_id = tostring(read_option("run-id"))
  end

  if has_cli_override("resume-from") then
    cfg.resume_from = tostring(read_option("resume-from"))
  end

  if cfg.catalog_path and cfg.catalog_path ~= "" then
    local manifest = external_catalog.read_manifest(cfg.catalog_path)
    if not has_cli_override("token-count") then
      cfg.token_count = tonumber(manifest.counts.tokens) or cfg.token_count
    end
    if not has_cli_override("pool-count") then
      cfg.pool_count = tonumber(manifest.counts.pools) or cfg.pool_count
    end
  end

  if has_cli_override("emit-universe-manifest") then
    local emit_universe_manifest = parse_boolean(read_option("emit-universe-manifest"))
    cfg.emit_universe_manifest = emit_universe_manifest
  end

  if not hot_pool_count_explicit then
    cfg.hot_pool_count = math.max(1, math.floor((cfg.pool_count * 0.025) + 0.5))
  end

  if not warm_pool_count_explicit then
    cfg.warm_pool_count = math.max(0, math.floor((cfg.pool_count * 0.15) + 0.5))
  end

  if (not hot_pool_count_explicit or not warm_pool_count_explicit) and
      ((cfg.hot_pool_count + cfg.warm_pool_count) > cfg.pool_count) then
    local overflow = (cfg.hot_pool_count + cfg.warm_pool_count) - cfg.pool_count

    if not warm_pool_count_explicit then
      local reduce_warm = math.min(cfg.warm_pool_count, overflow)
      cfg.warm_pool_count = cfg.warm_pool_count - reduce_warm
      overflow = overflow - reduce_warm
    end

    if overflow > 0 and not hot_pool_count_explicit then
      cfg.hot_pool_count = math.max(0, cfg.hot_pool_count - overflow)
    end
  end

  if has_cli_override("read-trending-mode") then
    cfg.read_trending_mode = tostring(read_option("read-trending-mode"))
  end

  return cfg
end

function M.validate(cfg)
  cfg.live_swap_inserts_per_sec = tonumber(cfg.live_swap_inserts_per_sec or option_definitions["live-swap-inserts-per-sec"][2])
  cfg.live_swap_retention = tonumber(cfg.live_swap_retention or option_definitions["live-swap-retention"][2])
  cfg.live_swap_retention_slack = tonumber(cfg.live_swap_retention_slack or option_definitions["live-swap-retention-slack"][2])
  cfg.live_swap_retention_delete_batch_size = tonumber(cfg.live_swap_retention_delete_batch_size or option_definitions["live-swap-retention-delete-batch-size"][2])
  cfg.live_swap_retention_check_interval_sec = tonumber(cfg.live_swap_retention_check_interval_sec or option_definitions["live-swap-retention-check-interval-sec"][2])
  cfg.live_candle_active_pool_count = tonumber(cfg.live_candle_active_pool_count or option_definitions["live-candle-active-pool-count"][2])
  cfg.live_candle_refresh_interval_sec = tonumber(cfg.live_candle_refresh_interval_sec or option_definitions["live-candle-refresh-interval-sec"][2])
  cfg.live_candle_shard_interval_sec = tonumber(cfg.live_candle_shard_interval_sec or option_definitions["live-candle-shard-interval-sec"][2])
  cfg.live_pool_stats_refresh_interval_sec = tonumber(cfg.live_pool_stats_refresh_interval_sec or option_definitions["live-pool-stats-refresh-interval-sec"][2])
  cfg.live_pool_stats_shard_interval_sec = tonumber(cfg.live_pool_stats_shard_interval_sec or option_definitions["live-pool-stats-shard-interval-sec"][2])
  cfg.live_event_refresh_interval_sec = tonumber(cfg.live_event_refresh_interval_sec or option_definitions["live-event-refresh-interval-sec"][2])
  cfg.live_event_batch_min = tonumber(cfg.live_event_batch_min or option_definitions["live-event-batch-min"][2])
  cfg.live_event_batch_max = tonumber(cfg.live_event_batch_max or option_definitions["live-event-batch-max"][2])
  cfg.read_pool_detail_weight = tonumber(cfg.read_pool_detail_weight or option_definitions["read-pool-detail-weight"][2])
  cfg.read_aggregation_weight = tonumber(cfg.read_aggregation_weight or option_definitions["read-aggregation-weight"][2])
  cfg.read_trending_weight = tonumber(cfg.read_trending_weight or option_definitions["read-trending-weight"][2])
  cfg.read_candles_weight = tonumber(cfg.read_candles_weight or option_definitions["read-candles-weight"][2])
  cfg.read_search_weight = tonumber(cfg.read_search_weight or option_definitions["read-search-weight"][2])

  assert(cfg.token_count > 0, "token-count must be > 0")
  assert(cfg.pool_count > 0, "pool-count must be > 0")
  assert(cfg.swap_count >= 0, "swap-count must be >= 0")
  assert(cfg.history_hours > 0, "history-hours must be > 0")
  assert(cfg.candle_interval_min > 0, "candle-interval-min must be > 0")
  assert(cfg.shard_count > 0, "shard-count must be > 0")
  assert(cfg.shard_id >= 0, "shard-id must be >= 0")
  assert(cfg.insert_batch_size > 0, "insert-batch-size must be > 0")
  assert(cfg.swap_append_initial_batch_size > 0, "swap-append-initial-batch-size must be > 0")
  assert(cfg.swap_append_min_batch_size > 0, "swap-append-min-batch-size must be > 0")
  assert(
    cfg.swap_append_min_batch_size <= cfg.swap_append_initial_batch_size,
    "swap-append-min-batch-size must be <= swap-append-initial-batch-size"
  )
  assert(cfg.live_batch_size > 0, "live-batch-size must be > 0")
  assert(cfg.live_swap_inserts_per_sec > 0, "live-swap-inserts-per-sec must be > 0")
  assert(cfg.live_swap_retention > 0, "live-swap-retention must be > 0")
  assert(cfg.live_swap_retention_slack >= 0, "live-swap-retention-slack must be >= 0")
  assert(cfg.live_swap_retention_delete_batch_size > 0, "live-swap-retention-delete-batch-size must be > 0")
  assert(cfg.live_swap_retention_check_interval_sec > 0, "live-swap-retention-check-interval-sec must be > 0")
  assert(cfg.live_candle_active_pool_count > 0, "live-candle-active-pool-count must be > 0")
  assert(cfg.live_candle_refresh_interval_sec > 0, "live-candle-refresh-interval-sec must be > 0")
  assert(cfg.live_candle_shard_interval_sec > 0, "live-candle-shard-interval-sec must be > 0")
  assert(cfg.live_pool_stats_refresh_interval_sec > 0, "live-pool-stats-refresh-interval-sec must be > 0")
  assert(cfg.live_pool_stats_shard_interval_sec > 0, "live-pool-stats-shard-interval-sec must be > 0")
  assert(cfg.live_event_refresh_interval_sec > 0, "live-event-refresh-interval-sec must be > 0")
  assert(cfg.live_event_batch_min > 0, "live-event-batch-min must be > 0")
  assert(cfg.live_event_batch_max > 0, "live-event-batch-max must be > 0")
  assert(cfg.live_event_batch_max >= cfg.live_event_batch_min, "live-event-batch-max must be >= live-event-batch-min")
  assert(cfg.hot_pool_count >= 0, "hot-pool-count must be >= 0")
  assert(cfg.warm_pool_count >= 0, "warm-pool-count must be >= 0")
  assert((cfg.hot_pool_count + cfg.warm_pool_count) <= cfg.pool_count, "hot-pool-count + warm-pool-count must be <= pool-count")

  local allowed_schema_modes = {
    auto = true,
    live = true,
    portable = true,
  }
  assert(allowed_schema_modes[cfg.schema_mode], "schema-mode must be auto, live, or portable")

  local allowed_phases = {
    bootstrap = true,
    ["shard-prepare"] = true,
    materialize = true,
  }
  assert(allowed_phases[cfg.phase], "phase must be bootstrap, shard-prepare, or materialize")
  assert(cfg.shard_id < cfg.shard_count, "shard-id must be less than shard-count")
  if cfg.phase == "shard-prepare" or cfg.phase == "materialize" then
    assert(cfg.run_id and cfg.run_id ~= "", string.format("run-id is required for phase=%s", cfg.phase))
  end

  local allowed_resume_from = {
    [""] = true,
    swaps = true,
  }
  local resume_from = tostring(cfg.resume_from or "")
  assert(allowed_resume_from[resume_from], "resume-from must be empty or swaps")
  if resume_from ~= "" then
    assert(cfg.phase == "shard-prepare", "resume-from can only be used with phase=shard-prepare")
  end

  local allowed_token_embedding_modes = {
    synthetic = true,
    provider = true,
    off = true,
  }
  assert(
    allowed_token_embedding_modes[cfg.token_embedding_mode],
    "token-embedding-mode must be synthetic, provider, or off"
  )
  assert(cfg.embedding_batch_size > 0, "embedding-batch-size must be > 0")

  assert(cfg.write_ratio >= 0 and cfg.write_ratio <= 100, "write-ratio must be between 0 and 100")
  assert(cfg.read_pool_detail_weight >= 0, "read-pool-detail-weight must be >= 0")
  assert(cfg.read_aggregation_weight >= 0, "read-aggregation-weight must be >= 0")
  assert(cfg.read_trending_weight >= 0, "read-trending-weight must be >= 0")
  assert(cfg.read_candles_weight >= 0, "read-candles-weight must be >= 0")
  assert(cfg.read_search_weight >= 0, "read-search-weight must be >= 0")

  local allowed_trending_modes = {
    light = true,
    heavy = true,
  }
  assert(allowed_trending_modes[cfg.read_trending_mode], "read-trending-mode must be light or heavy")
end

function M.print_summary(cfg)
  print("Resolved Config")
  print(string.format("  phase: %s", cfg.phase))
  print(string.format("  profile: %s", cfg.profile))
  print(string.format("  token_count: %d", cfg.token_count))
  print(string.format("  pool_count: %d", cfg.pool_count))
  print(string.format("  swap_count: %d", cfg.swap_count))
  print(string.format("  shard_count: %d", cfg.shard_count))
  print(string.format("  shard_id: %d", cfg.shard_id))
  print(string.format("  hot_pool_count: %d", cfg.hot_pool_count))
  print(string.format("  warm_pool_count: %d", cfg.warm_pool_count))
  print(string.format("  schema_only: %s", tostring(cfg.schema_only)))
  print(string.format("  schema_mode: %s", cfg.schema_mode))
  print(string.format("  token_embedding_mode: %s", cfg.token_embedding_mode))
  print(string.format("  history_hours: %d", cfg.history_hours))
  print(string.format("  candle_interval_min: %d", cfg.candle_interval_min))
  print(string.format("  swap_append_initial_batch_size: %d", cfg.swap_append_initial_batch_size))
  print(string.format("  swap_append_min_batch_size: %d", cfg.swap_append_min_batch_size))
  print(string.format("  live_swap_inserts_per_sec: %d", cfg.live_swap_inserts_per_sec))
  print(string.format("  live_swap_retention: %d", cfg.live_swap_retention))
  print(string.format("  live_candle_active_pool_count: %d", cfg.live_candle_active_pool_count))
  print(string.format("  live_candle_shard_interval_sec: %d", cfg.live_candle_shard_interval_sec))
  print(string.format("  live_pool_stats_refresh_interval_sec: %d", cfg.live_pool_stats_refresh_interval_sec))
  print(string.format("  live_pool_stats_shard_interval_sec: %d", cfg.live_pool_stats_shard_interval_sec))
  print(string.format("  live_event_refresh_interval_sec: %d", cfg.live_event_refresh_interval_sec))
  if cfg.catalog_path and cfg.catalog_path ~= "" then
    print(string.format("  catalog_path: %s", cfg.catalog_path))
  end
  if cfg.resume_from and cfg.resume_from ~= "" then
    print(string.format("  resume_from: %s", cfg.resume_from))
  end
end

return M
