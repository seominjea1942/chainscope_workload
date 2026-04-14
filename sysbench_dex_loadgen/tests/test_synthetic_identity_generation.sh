#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/result.txt"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local universe = require("universe")
local synthetic_identity = require("synthetic_identity")

local imported = {
  tokens = {},
  pools = {},
}

imported.tokens[#imported.tokens + 1] = {
  address = "real-quote-usdc",
  symbol = "USDC",
  name = "USD Coin",
  is_quote = true,
  price_seed_usd = 1.0,
  snapshot_at = "2026-03-30T00:00:00Z",
  category = "quote",
}

imported.tokens[#imported.tokens + 1] = {
  address = "real-quote-sol",
  symbol = "SOL",
  name = "Solana",
  is_quote = true,
  price_seed_usd = 150.0,
  snapshot_at = "2026-03-30T00:00:00Z",
  category = "quote",
}

for index = 1, 18 do
  imported.tokens[#imported.tokens + 1] = {
    address = string.format("real-token-%02d", index),
    symbol = string.format("RTK%02d", index),
    name = string.format("Real Token %02d", index),
    is_quote = false,
    price_seed_usd = 0.5 + (index * 0.07),
    snapshot_at = "2026-03-30T00:00:00Z",
    category = "legacy",
  }
end

for index = 1, 8 do
  imported.pools[#imported.pools + 1] = {
    address = string.format("real-pool-%02d", index),
    dex = "Raydium",
    token_base_address = string.format("real-token-%02d", index),
    token_base_symbol = string.format("RTK%02d", index),
    token_quote_address = "real-quote-usdc",
    token_quote_symbol = "USDC",
    price_usd = 0.75 + (index * 0.05),
    price_change_24h = index,
    volume_24h = 1000 + (index * 100),
    liquidity_usd = 5000 + (index * 250),
    snapshot_at = "2026-03-30T00:00:00Z",
  }
end

local cfg = {
  token_count = 60,
  pool_count = 28,
  hot_pool_count = 4,
  warm_pool_count = 8,
  shard_count = 1,
}

local out = universe.build(imported, cfg)
local imported_token_addresses = {}
local imported_pool_addresses = {}
for _, token in ipairs(imported.tokens) do
  imported_token_addresses[token.address] = true
end
for _, pool in ipairs(imported.pools) do
  imported_pool_addresses[pool.address] = true
end

local function is_base58(value)
  return value:match("^[1-9A-HJ-NP-Za-km-z]+$") ~= nil
end

local wallet_first = synthetic_identity.wallet_address(1, 20260408)
local wallet_second = synthetic_identity.wallet_address(2, 20260408)
local wallet_repeated = synthetic_identity.wallet_address(1, 20260408)
local first_profile = synthetic_identity.token_profile(1)
local second_cycle_profile = synthetic_identity.token_profile(21)
local tx_sig = synthetic_identity.transaction_signature("swap", "history:20260408:1")

assert(is_base58(wallet_first), "synthetic wallet address must be base58-like")
assert(#wallet_first >= 32 and #wallet_first <= 44, "synthetic wallet address length must be 32-44")
assert(not wallet_first:match("^wallet_"), "synthetic wallet address must not use wallet_ prefix")
assert(wallet_first ~= wallet_second, "distinct wallet indexes must produce distinct addresses")
assert(wallet_first == wallet_repeated, "same wallet index and seed must be stable")
assert(first_profile.symbol == "PULSE", "first-cycle symbol must remain canonical")
assert(first_profile.name == "Pulse", "first-cycle name must remain canonical")
assert(second_cycle_profile.name == first_profile.name, "later cycles must keep names stable")
assert(second_cycle_profile.category == first_profile.category, "later cycles must keep categories stable")
assert(second_cycle_profile.symbol ~= first_profile.symbol, "later cycles must derive new symbols")
assert(second_cycle_profile.symbol:match("^[A-Z]+$"), "later-cycle symbols must be uppercase letters")
assert(#second_cycle_profile.symbol >= 4 and #second_cycle_profile.symbol <= 6, "later-cycle symbols must stay compact")
assert(is_base58(tx_sig), "synthetic tx signature must be base58-like")
assert(#tx_sig >= 64 and #tx_sig <= 96, "synthetic tx signature must be 64-96")
assert(not tx_sig:match("^swap_"), "synthetic tx signature must not use swap_ prefix")

local categories = {}
local seen_symbols = {}
local unique_symbol_count = 0
local synthetic_token_count = 0
local synthetic_pool_count = 0
local synthetic_symbol_total_len = 0
local allowed_categories = {
  defi = true,
  meme = true,
  gaming = true,
  nft = true,
  infrastructure = true,
}

for _, token in ipairs(out.tokens) do
  if imported_token_addresses[token.address] then
    if token.address == "real-token-01" then
      assert(token.category == "legacy")
    end
  else
    synthetic_token_count = synthetic_token_count + 1
    assert(is_base58(token.address), "synthetic token address must be base58-like")
    assert(#token.address >= 32 and #token.address <= 44, "synthetic token address length must be 32-44")
    assert(not token.address:match("^tok_"), "synthetic token address must not use tok_ prefix")
    assert(not token.name:match("%d"), "synthetic token name must not contain digits")
    assert(token.symbol:match("^[A-Z]+$"), "synthetic token symbol must be uppercase letters only")
    assert(#token.symbol >= 3 and #token.symbol <= 5, "synthetic token symbol length must be 3-5")
    assert(not token.symbol:match("%d"), "synthetic token symbol must not contain digits")
    assert(allowed_categories[token.category], "synthetic token category must use the new set")
    assert(token.logo_url ~= nil and token.logo_url ~= "", "synthetic token must have a logo_url fallback")
    synthetic_symbol_total_len = synthetic_symbol_total_len + #token.symbol
    categories[token.category] = true
    if not seen_symbols[token.symbol] then
      unique_symbol_count = unique_symbol_count + 1
    end
    seen_symbols[token.symbol] = true
  end
end

for _, pool in ipairs(out.pools) do
  if not imported_pool_addresses[pool.address] then
    synthetic_pool_count = synthetic_pool_count + 1
    assert(is_base58(pool.address), "synthetic pool address must be base58-like")
    assert(#pool.address >= 32 and #pool.address <= 44, "synthetic pool address length must be 32-44")
    assert(not pool.address:match("^pool_"), "synthetic pool address must not use pool_ prefix")
  end
end

assert(synthetic_token_count == 40)
assert(synthetic_pool_count == 20)
assert(unique_symbol_count == synthetic_token_count, "synthetic symbols must stay unique across cycles")
assert((synthetic_symbol_total_len / synthetic_token_count) <= 5, "synthetic symbol average length must stay audit-safe")
assert(categories.defi and categories.meme and categories.gaming and categories.nft and categories.infrastructure)
assert(seen_symbols.PULSE and seen_symbols.DRIFT and seen_symbols.HELIO and seen_symbols.ASTRA)

print("ok")
EOF

grep -q '^ok$' "$tmpdir/result.txt"
