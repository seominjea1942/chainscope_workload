#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local universe = require("universe")

local function expect_duplicate_error(imported, expected_fragment)
  local ok, err = pcall(function()
    universe.build(imported, {
      token_count = 8,
      pool_count = 10,
      hot_pool_count = 2,
      warm_pool_count = 4,
      shard_count = 1,
    })
  end)

  assert(not ok, "expected duplicate-address validation failure")
  assert(tostring(err):find(expected_fragment, 1, true), string.format(
    "expected error to contain %q, got %s",
    expected_fragment,
    tostring(err)
  ))
end

expect_duplicate_error({
  tokens = {
    {
      address = "dup-token",
      symbol = "USDC",
      name = "USD Coin",
      is_quote = true,
      price_seed_usd = 1.0,
      snapshot_at = "2026-04-01T00:00:00Z",
      category = "quote",
    },
    {
      address = "dup-token",
      symbol = "USDT",
      name = "Tether",
      is_quote = true,
      price_seed_usd = 1.0,
      snapshot_at = "2026-04-01T00:00:00Z",
      category = "quote",
    },
  },
  pools = {},
}, "duplicate token address")

expect_duplicate_error({
  tokens = {
    {
      address = "quote-usdc",
      symbol = "USDC",
      name = "USD Coin",
      is_quote = true,
      price_seed_usd = 1.0,
      snapshot_at = "2026-04-01T00:00:00Z",
      category = "quote",
    },
    {
      address = "base-aaa",
      symbol = "AAA",
      name = "Token AAA",
      is_quote = false,
      price_seed_usd = 2.0,
      snapshot_at = "2026-04-01T00:00:00Z",
      category = "defi",
    },
    {
      address = "base-bbb",
      symbol = "BBB",
      name = "Token BBB",
      is_quote = false,
      price_seed_usd = 3.0,
      snapshot_at = "2026-04-01T00:00:00Z",
      category = "defi",
    },
  },
  pools = {
    {
      address = "dup-pool",
      dex = "Raydium",
      token_base_address = "base-aaa",
      token_base_symbol = "AAA",
      token_quote_address = "quote-usdc",
      token_quote_symbol = "USDC",
      price_usd = 2.0,
      volume_24h = 1000,
      liquidity_usd = 5000,
      snapshot_at = "2026-04-01T00:00:00Z",
    },
    {
      address = "dup-pool",
      dex = "Orca",
      token_base_address = "base-bbb",
      token_base_symbol = "BBB",
      token_quote_address = "quote-usdc",
      token_quote_symbol = "USDC",
      price_usd = 3.0,
      volume_24h = 2000,
      liquidity_usd = 6000,
      snapshot_at = "2026-04-01T00:00:00Z",
    },
  },
}, "duplicate pool address")

print("ok")
EOF
