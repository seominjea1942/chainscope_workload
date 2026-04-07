local profiles = require("profiles")

local M = {}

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
  ["catalog-path"] = {"External distilled catalog directory", ""},
  ["run-id"] = {"Prepare run identifier", ""},
  ["shard-count"] = {"Total shard count", 1},
  ["shard-id"] = {"Current shard id", 0},
  ["insert-batch-size"] = {"Insert batch size", 500},
  ["live-batch-size"] = {"Rows per live write batch", 100},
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
  ["read-pool-detail-weight"] = {"Pool detail read weight", 40},
  ["read-aggregation-weight"] = {"Aggregation read weight", 30},
  ["read-trending-weight"] = {"Trending read weight", 30},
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
  ["insert-batch-size"] = true,
  ["live-batch-size"] = true,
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

local function value_matches_default(value, default_value)
  if value == nil then
    return false
  end

  if type(default_value) == "boolean" then
    return parse_boolean(value) == default_value
  end

  if type(default_value) == "number" then
    return tonumber(value) == default_value
  end

  return tostring(value) == tostring(default_value)
end

local function has_cli_override(name)
  local definition = option_definitions[name]
  return definition ~= nil and not value_matches_default(read_option(name), definition[2])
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
    ["insert-batch-size"] = "insert_batch_size",
    ["live-batch-size"] = "live_batch_size",
    ["hot-pool-count"] = "hot_pool_count",
    ["warm-pool-count"] = "warm_pool_count",
    ["hot-pool-ratio"] = "hot_pool_ratio",
    ["top-pool-volume-share"] = "top_pool_volume_share",
    ["new-pool-ratio"] = "new_pool_ratio",
    ["whale-wallet-ratio"] = "whale_wallet_ratio",
    ["bot-wallet-ratio"] = "bot_wallet_ratio",
    ["event-rate"] = "event_rate",
    ["spike-probability"] = "spike_probability",
  }

  for option_name, field_name in pairs(numeric_fields) do
    if has_cli_override(option_name) then
      local value = parse_number(read_option(option_name))
      if not (value == 0 and positive_only_options[option_name]) then
        cfg[field_name] = value
      end
    end
  end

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

  if has_cli_override("catalog-path") then
    cfg.catalog_path = tostring(read_option("catalog-path"))
  end

  if has_cli_override("run-id") then
    cfg.run_id = tostring(read_option("run-id"))
  end

  if has_cli_override("emit-universe-manifest") then
    local emit_universe_manifest = parse_boolean(read_option("emit-universe-manifest"))
    cfg.emit_universe_manifest = emit_universe_manifest
  end

  if has_cli_override("read-trending-mode") then
    cfg.read_trending_mode = tostring(read_option("read-trending-mode"))
  end

  return cfg
end

function M.validate(cfg)
  assert(cfg.token_count > 0, "token-count must be > 0")
  assert(cfg.pool_count > 0, "pool-count must be > 0")
  assert(cfg.swap_count >= 0, "swap-count must be >= 0")
  assert(cfg.history_hours > 0, "history-hours must be > 0")
  assert(cfg.candle_interval_min > 0, "candle-interval-min must be > 0")
  assert(cfg.shard_count > 0, "shard-count must be > 0")
  assert(cfg.shard_id >= 0, "shard-id must be >= 0")
  assert(cfg.insert_batch_size > 0, "insert-batch-size must be > 0")
  assert(cfg.live_batch_size > 0, "live-batch-size must be > 0")
  assert(cfg.hot_pool_count >= 0, "hot-pool-count must be >= 0")
  assert(cfg.warm_pool_count >= 0, "warm-pool-count must be >= 0")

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

  assert(cfg.write_ratio >= 0 and cfg.write_ratio <= 100, "write-ratio must be between 0 and 100")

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
  print(string.format("  history_hours: %d", cfg.history_hours))
  print(string.format("  candle_interval_min: %d", cfg.candle_interval_min))
  if cfg.catalog_path and cfg.catalog_path ~= "" then
    print(string.format("  catalog_path: %s", cfg.catalog_path))
  end
end

return M
