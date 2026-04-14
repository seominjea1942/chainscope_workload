local source = debug.getinfo(1, "S").source
local root = source:match("^@(.*/)") or "./"
root = root:gsub("/tests/$", "/")

package.path = table.concat({
  root .. "?.lua",
  root .. "lib/?.lua",
  package.path,
}, ";")

local auxiliary = require("auxiliary")
local db_snapshot = require("db_snapshot")
local vector_tables = require("vector_tables")

local tokens = {
  {address = "token_alpha", symbol = "ALPHA", name = "Alpha Token", logo_url = "https://example.invalid/a.png"},
  {address = "token_beta", symbol = "BETA", name = "Beta Token", logo_url = "https://example.invalid/b.png"},
  {address = "token_gamma", symbol = "GAMMA", name = "Gamma Token", logo_url = "https://example.invalid/g.png"},
}

local pools = {
  {
    address = "pool_alpha",
    dex = "Orca",
    token_base_address = "token_alpha",
    token_base_symbol = "ALPHA",
    token_quote_address = "token_beta",
    token_quote_symbol = "BETA",
    price_usd = 1.25,
    volume_5m = 120,
    volume_1h = 640,
    volume_24h = 1200,
    liquidity_usd = 5400,
    market_cap = 22000,
    price_change_24h = 4.5,
    pool_created_at_epoch = 1712600000000,
    last_updated_epoch = 1712700000000,
  },
  {
    address = "pool_beta",
    dex = "Raydium",
    token_base_address = "token_gamma",
    token_base_symbol = "GAMMA",
    token_quote_address = "token_beta",
    token_quote_symbol = "BETA",
    price_usd = 0.42,
    volume_5m = 40,
    volume_1h = 240,
    volume_24h = 640,
    liquidity_usd = 2200,
    market_cap = 11000,
    price_change_24h = -3.25,
    pool_created_at_epoch = 1712605000000,
    last_updated_epoch = 1712705000000,
  },
}

local price_history = {
  {pool_address = "pool_alpha", timestamp = 100, open = 1.10, high = 1.20, low = 1.05, close = 1.15, volume = 12},
  {pool_address = "pool_alpha", timestamp = 200, open = 1.15, high = 1.25, low = 1.10, close = 1.23, volume = 14},
  {pool_address = "pool_alpha", timestamp = 300, open = 1.23, high = 1.32, low = 1.18, close = 1.29, volume = 18},
  {pool_address = "pool_beta", timestamp = 120, open = 0.40, high = 0.43, low = 0.39, close = 0.42, volume = 9},
  {pool_address = "pool_beta", timestamp = 240, open = 0.42, high = 0.44, low = 0.41, close = 0.43, volume = 11},
}

local swaps = {
  {signature = "swap_1", timestamp = 1000, pool_address = "pool_alpha", dex = "Orca", side = "buy", usd_value = 12.3, trader_wallet = "wallet_1"},
  {signature = "swap_2", timestamp = 1200, pool_address = "pool_alpha", dex = "Orca", side = "sell", usd_value = 6.1, trader_wallet = "wallet_2"},
  {signature = "swap_3", timestamp = 1500, pool_address = "pool_beta", dex = "Raydium", side = "buy", usd_value = 3.3, trader_wallet = "wallet_3"},
}

local cfg = {
  shape_embedding_dim = 6,
  cache_ttl_seconds = 60,
}

local function project_rows(rows, columns)
  local out = {}
  for index, row in ipairs(rows) do
    out[index] = {}
    for _, column in ipairs(columns) do
      out[index][column] = row[column]
    end
  end
  return out
end

local function assert_rows_equal(label, actual, expected, columns)
  assert(#actual == #expected, string.format("%s row count mismatch: %d ~= %d", label, #actual, #expected))
  for index = 1, #expected do
    for _, column in ipairs(columns) do
      local lhs = actual[index][column]
      local rhs = expected[index][column]
      assert(lhs == rhs, string.format(
        "%s[%d].%s mismatch: %s ~= %s",
        label,
        index,
        column,
        tostring(lhs),
        tostring(rhs)
      ))
    end
  end
end

local legacy_shape = vector_tables.build_pattern_shape_embeddings(pools, price_history, cfg)
local legacy_snapshots = auxiliary.build_pool_snapshots(pools, price_history, cfg)
local legacy_metrics = auxiliary.build_performance_metrics({
  tokens = tokens,
  pools = pools,
  price_history = price_history,
  swaps = swaps,
})
local legacy_templates = auxiliary.build_event_templates({
  tokens = tokens,
  pools = pools,
  price_history = price_history,
  swaps = swaps,
})
local legacy_cache = auxiliary.build_api_cache({
  tokens = tokens,
  pools = pools,
  price_history = price_history,
  swaps = swaps,
  cache_ttl_seconds = cfg.cache_ttl_seconds,
})

local price_summary = db_snapshot.summarize_price_history_rows(price_history)
local swap_summary = db_snapshot.summarize_swap_rows(swaps)

local scalable_shape = vector_tables.build_pattern_shape_embeddings_from_summary(
  pools,
  price_summary.rows,
  cfg
)
local scalable_snapshots = auxiliary.build_pool_snapshots_from_summary(
  pools,
  price_summary.rows,
  cfg
)
local scalable_metrics = auxiliary.build_performance_metrics_from_summary({
  tokens = tokens,
  pools = pools,
  price_history_summary = price_summary.rows,
  price_history_count = price_summary.count,
  price_history_latest_timestamp = price_summary.latest_timestamp,
  swap_count = swap_summary.count,
  swap_latest_timestamp = swap_summary.latest_timestamp,
})
local scalable_templates = auxiliary.build_event_templates_from_summary({
  tokens = tokens,
  pools = pools,
  price_history_latest_timestamp = price_summary.latest_timestamp,
  swap_latest_timestamp = swap_summary.latest_timestamp,
  swap_template_samples = swap_summary.template_samples,
})
local scalable_cache = auxiliary.build_api_cache_from_summary({
  tokens = tokens,
  pools = pools,
  price_history_count = price_summary.count,
  price_history_latest_timestamp = price_summary.latest_timestamp,
  swap_count = swap_summary.count,
  swap_latest_timestamp = swap_summary.latest_timestamp,
  cache_ttl_seconds = cfg.cache_ttl_seconds,
})

assert_rows_equal("pattern_shape_embeddings", scalable_shape, legacy_shape, {
  "pool_address",
  "token_base_symbol",
  "token_quote_symbol",
  "pair_name",
  "dex",
  "embedding",
  "volume_24h",
  "liquidity_usd",
  "price_usd",
  "price_change_24h",
  "ohlcv_source",
  "candle_count",
  "updated_at",
})

assert_rows_equal("pool_snapshots", scalable_snapshots, legacy_snapshots, {
  "pool_address",
  "snapshot_time",
  "price_usd",
  "volume_5m",
  "volume_1h",
  "volume_24h",
  "liquidity_usd",
  "txns_5m",
  "txns_1h",
})

assert_rows_equal("performance_metrics", scalable_metrics, legacy_metrics, {
  "metric_type",
  "value",
  "recorded_at",
})

assert_rows_equal("event_templates", scalable_templates, legacy_templates, {
  "event_type",
  "token_symbol",
  "token_logo_url",
  "description_template",
  "wallet_address",
  "amount_usd",
  "dex_name",
  "tx_hash",
  "collected_at",
})

assert_rows_equal("api_cache", scalable_cache, legacy_cache, {
  "cache_key",
  "value",
  "expires_at",
})

local fake = {
  queries = {},
}

function fake:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

local vector_counts = vector_tables.seed_dynamic(fake, {
  pools = pools,
  price_history_summary = price_summary.rows,
  shape_embedding_dim = cfg.shape_embedding_dim,
})
assert(vector_counts.pattern_shape_embeddings == #legacy_shape)

local auxiliary_counts = auxiliary.seed(fake, {
  tokens = tokens,
  pools = pools,
  price_history_summary = price_summary.rows,
  price_history_count = price_summary.count,
  price_history_latest_timestamp = price_summary.latest_timestamp,
  swap_count = swap_summary.count,
  swap_latest_timestamp = swap_summary.latest_timestamp,
  swap_template_samples = swap_summary.template_samples,
  cache_ttl_seconds = cfg.cache_ttl_seconds,
})
assert(auxiliary_counts.pool_snapshots == #legacy_snapshots)
assert(auxiliary_counts.performance_metrics == #legacy_metrics)
assert(auxiliary_counts.event_templates == #legacy_templates)
assert(auxiliary_counts.api_cache == #legacy_cache)

local no_history_fake = {
  queries = {},
}

function no_history_fake:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

auxiliary.seed(no_history_fake, {
  tokens = tokens,
  pools = pools,
  price_history_summary = {},
  price_history_count = 0,
  price_history_latest_timestamp = 0,
  swap_count = 0,
  swap_latest_timestamp = 0,
  swap_template_samples = {},
  cache_ttl_seconds = cfg.cache_ttl_seconds,
})

local joined = table.concat(fake.queries, "\n")
assert(joined:find("INSERT INTO pattern_shape_embeddings", 1, true))
assert(joined:find("INSERT INTO pool_snapshots", 1, true))
assert(joined:find("INSERT INTO performance_metrics", 1, true))
assert(joined:find("INSERT INTO event_templates", 1, true))
assert(joined:find("INSERT INTO api_cache", 1, true))
assert(not joined:find("1970-01-01 00:00:00", 1, true))

local no_history_joined = table.concat(no_history_fake.queries, "\n")
assert(not no_history_joined:find("1970-01-01 00:00:00", 1, true))

print("materialize scaling compatibility ok")
