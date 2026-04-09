#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/result.txt"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local auxiliary = require("auxiliary")
local derive = require("derive")
local reference = require("reference")
local synthetic_identity = require("synthetic_identity")

local expected = {
  USDC = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v",
  USDT = "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB",
  SOL = "So11111111111111111111111111111111111111112",
  RAY = "4k3Dyjzvzp8eMZWUXbBCjEvwSkkk59S5iCNLY3QrkX6R",
  JUP = "JUPyiwrYJFskUPiHa7hkeR8VUtAeFoSYbKedZNsDvCN",
  PYTH = "HZ1JovNiVvGrGNiiYvEozEVgZ58xaU3RKwX8eACQBCt3",
}

local seen = {}
for _, asset in ipairs(reference.quote_assets) do
  seen[asset.symbol] = asset.address
end
for _, asset in ipairs(reference.named_assets) do
  seen[asset.symbol] = asset.address
end

for symbol, address in pairs(expected) do
  assert(seen[symbol] == address, symbol .. " must use canonical address")
end

local sig = synthetic_identity.transaction_signature("swap", "seed:1")
assert(sig:match("^[1-9A-HJ-NP-Za-km-z]+$"))
assert(#sig >= 64 and #sig <= 96)
assert(not sig:match("^swap_"))
assert(not sig:match("^live_"))
assert(not sig:match("^template_"))

local templates = auxiliary.build_event_templates({
  pools = {
    {address = "pool_1", dex = "Raydium", token_base_address = "token_1", token_base_symbol = "RAY", volume_24h = 1000, liquidity_usd = 5000},
  },
  tokens = {
    {address = "token_1", symbol = "RAY", name = "Raydium"},
  },
  swaps = {},
})

assert(#templates > 0)
for _, row in ipairs(templates) do
  assert(not tostring(row.tx_hash):match("^template_"), "fallback tx hash must not use template_ prefix")
  assert(not tostring(row.description_template):find("observed on", 1, true), "template copy must drop placeholder wording")
end

local function make_result(rows)
  return {
    nrows = #rows,
    _rows = rows,
    _index = 0,
    fetch_row = function(self)
      self._index = self._index + 1
      return self._rows[self._index]
    end,
  }
end

local fake_con = {insert_sqls = {}}
function fake_con:query(sql)
  if sql:find("FROM swap_transactions", 1, true) then
    return make_result({
      {"1000000000000", "pool_1", "Raydium", "wallet_buy", "750", "buy", "smart_money", "RAY", "USDC", "5000"},
      {"1000000001000", "pool_1", "Raydium", "wallet_whale", "2500", "buy", "whale", "RAY", "USDC", "5000"},
      {"1000000002000", "pool_1", "Raydium", "wallet_sell", "120", "sell", "retail", "RAY", "USDC", "5000"},
    })
  end

  if sql:find("FROM pools", 1, true) then
    return make_result({
      {"pool_1", "Raydium", "RAY", "USDC", "5000", "10000", "1000000000000"},
    })
  end

  if sql:find("INSERT INTO defi_events", 1, true) then
    self.insert_sqls[#self.insert_sqls + 1] = sql
    return true
  end

  return true
end

derive.seed_events(fake_con, {event_count = 50, pool_count = 1})
local captured_sql = table.concat(fake_con.insert_sqls, "\n")
assert(captured_sql:find("buy-side", 1, true), "generated descriptions must use the side token in a readable form")
assert(not captured_sql:find("Whale flow on Buy at", 1, true), "generated descriptions must not misorder template arguments")

print("ok")
EOF

grep -q '^ok$' "$tmpdir/result.txt"
