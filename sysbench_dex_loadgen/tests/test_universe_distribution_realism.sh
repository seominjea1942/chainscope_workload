#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/result.txt"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local external_catalog = require("external_catalog")
local universe = require("universe")

local imported = external_catalog.load("sysbench_dex_loadgen/tests/fixtures/external_catalog")
local cfg = {
  token_count = 10000,
  pool_count = 20000,
  hot_pool_count = 500,
  warm_pool_count = 2000,
  shard_count = 4,
  seed = 42,
}

local out = universe.build(imported, cfg)
local pools = out.pools
local n = #pools

local function distinct_ratio(field)
  local seen = {}
  for _, pool in ipairs(pools) do
    seen[tostring(pool[field])] = true
  end
  local count = 0
  for _ in pairs(seen) do
    count = count + 1
  end
  return count / n, count
end

local function proportion(fn)
  local count = 0
  for _, pool in ipairs(pools) do
    if fn(pool) then
      count = count + 1
    end
  end
  return count / n, count
end

local function pearson(field_x, field_y)
  local sumx, sumy, sumxy, sumx2, sumy2 = 0, 0, 0, 0, 0
  for _, pool in ipairs(pools) do
    local x = tonumber(pool[field_x]) or 0
    local y = tonumber(pool[field_y]) or 0
    sumx = sumx + x
    sumy = sumy + y
    sumxy = sumxy + (x * y)
    sumx2 = sumx2 + (x * x)
    sumy2 = sumy2 + (y * y)
  end

  local meanx = sumx / n
  local meany = sumy / n
  local cov = (sumxy / n) - (meanx * meany)
  local varx = (sumx2 / n) - (meanx * meanx)
  local vary = (sumy2 / n) - (meany * meany)

  return cov / math.sqrt(varx * vary)
end

local distinct_thresholds = {
  {field = "price_usd", min_ratio = 0.10},
  {field = "volume_24h", min_ratio = 0.30},
  {field = "liquidity_usd", min_ratio = 0.30},
  {field = "market_cap", min_ratio = 0.10},
  {field = "txns_5m_buys", min_ratio = 0.04},
  {field = "txns_5m_sells", min_ratio = 0.04},
  {field = "txns_1h_buys", min_ratio = 0.04},
  {field = "txns_1h_sells", min_ratio = 0.04},
  {field = "txns_24h_buys", min_ratio = 0.04},
  {field = "txns_24h_sells", min_ratio = 0.04},
}

for _, check in ipairs(distinct_thresholds) do
  local ratio, count = distinct_ratio(check.field)
  assert(
    ratio >= check.min_ratio,
    string.format("%s distinct ratio too low: %.4f (%d/%d)", check.field, ratio, count, n)
  )
end

local under_001 = proportion(function(pool) return pool.price_usd > 0 and pool.price_usd <= 0.01 end)
local between_001_1 = proportion(function(pool) return pool.price_usd > 0.01 and pool.price_usd <= 1 end)
local between_1_20 = proportion(function(pool) return pool.price_usd > 1 and pool.price_usd <= 20 end)
local between_20_200 = proportion(function(pool) return pool.price_usd > 20 and pool.price_usd <= 200 end)
local above_200 = proportion(function(pool) return pool.price_usd > 200 end)

assert(under_001 >= 0.45, string.format("expected >=45%% under $0.01, got %.4f", under_001))
assert(between_001_1 >= 0.18, string.format("expected >=18%% in $0.01-$1, got %.4f", between_001_1))
assert(between_1_20 >= 0.06, string.format("expected >=6%% in $1-$20, got %.4f", between_1_20))
assert(between_20_200 >= 0.02, string.format("expected >=2%% in $20-$200, got %.4f", between_20_200))
assert(above_200 <= 0.05, string.format("expected <=5%% above $200, got %.4f", above_200))

local corr = pearson("price_usd", "volume_24h")
assert(math.abs(corr) < 0.35, string.format("price/volume correlation too high: %.4f", corr))

print("ok")
EOF

grep -q '^ok$' "$tmpdir/result.txt"
