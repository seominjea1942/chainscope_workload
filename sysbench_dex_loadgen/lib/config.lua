local profiles = require("profiles")
local external_catalog = require("external_catalog")

local M = {}

local option_definitions = {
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
  ["insert-batch-size"] = {"Insert batch size", 500},
  ["live-batch-size"] = {"Rows per live write batch", 100},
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
  ["insert-batch-size"] = true,
  ["live-batch-size"] = true,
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
    ["seed"] = "seed",
    ["embedding-batch-size"] = "embedding_batch_size",
    ["insert-batch-size"] = "insert_batch_size",
    ["live-batch-size"] = "live_batch_size",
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

  if has_cli_override("token-embedding-mode") then
    cfg.token_embedding_mode = tostring(read_option("token-embedding-mode"))
  end

  if has_cli_override("embedding-model") then
    cfg.embedding_model = tostring(read_option("embedding-model"))
  end

  if has_cli_override("catalog-path") then
    cfg.catalog_path = tostring(read_option("catalog-path"))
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
  assert(cfg.insert_batch_size > 0, "insert-batch-size must be > 0")
  assert(cfg.live_batch_size > 0, "live-batch-size must be > 0")

  local allowed_schema_modes = {
    auto = true,
    live = true,
    portable = true,
  }
  assert(allowed_schema_modes[cfg.schema_mode], "schema-mode must be auto, live, or portable")

  local allowed_token_embedding_modes = {
    synthetic = true,
    provider = true,
    off = true,
  }
  assert(
    allowed_token_embedding_modes[cfg.token_embedding_mode],
    "token-embedding-mode must be synthetic, provider, or off"
  )

  assert(cfg.write_ratio >= 0 and cfg.write_ratio <= 100, "write-ratio must be between 0 and 100")

  local allowed_trending_modes = {
    light = true,
    heavy = true,
  }
  assert(allowed_trending_modes[cfg.read_trending_mode], "read-trending-mode must be light or heavy")
end

function M.print_summary(cfg)
  print("Resolved Config")
  print(string.format("  profile: %s", cfg.profile))
  print(string.format("  token_count: %d", cfg.token_count))
  print(string.format("  pool_count: %d", cfg.pool_count))
  print(string.format("  swap_count: %d", cfg.swap_count))
  print(string.format("  schema_only: %s", tostring(cfg.schema_only)))
  print(string.format("  schema_mode: %s", cfg.schema_mode))
  print(string.format("  token_embedding_mode: %s", cfg.token_embedding_mode))
  print(string.format("  history_hours: %d", cfg.history_hours))
  print(string.format("  candle_interval_min: %d", cfg.candle_interval_min))
  if cfg.catalog_path and cfg.catalog_path ~= "" then
    print(string.format("  catalog_path: %s", cfg.catalog_path))
  end
end

return M
