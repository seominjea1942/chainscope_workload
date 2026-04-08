#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path
local universe = require("universe")

local imported = {
  tokens = {
    {
      address = "quote_1",
      symbol = "USDC",
      name = "USD Coin",
      snapshot_at = "2026-04-01T15:39:00Z",
      is_quote = true,
      price_seed_usd = 1,
    },
    {
      address = "base_1",
      symbol = "MOON",
      name = "Moon",
      snapshot_at = "2026-04-01T15:39:00Z",
      is_quote = false,
      price_seed_usd = 2,
    },
  },
  pools = {
    {
      address = "pool_1",
      token_base_address = "base_1",
      token_quote_address = "quote_1",
      token_base_symbol = "MOON",
      token_quote_symbol = "USDC",
      price_usd = 2,
      liquidity_usd = 1000,
      volume_24h = 2500,
      snapshot_at = "2026-04-01T15:39:00Z",
      price_change_5m = 483,
      price_change_1h = 1192,
      price_change_6h = 5956193,
      price_change_24h = 6438460,
    },
  },
}

local out = universe.build(imported, {
  token_count = 2,
  pool_count = 1,
  hot_pool_count = 1,
  warm_pool_count = 0,
  shard_count = 1,
})

local pool = assert(out.pools[1])
assert(pool.price_change_5m == 25, "expected 5m change clamp")
assert(pool.price_change_1h == 90, "expected 1h change clamp")
assert(pool.price_change_6h == 180, "expected 6h change clamp")
assert(pool.price_change_24h == 350, "expected 24h change clamp")
EOF
