#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

lua - "$ROOT_DIR" <<'LUA'
local root = arg[1]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local catalog = require("catalog")
local vector_tables = require("vector_tables")

local fake_catalog = { queries = {} }
function fake_catalog:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

local seeded = catalog.seed(fake_catalog, {
  token_count = 10,
  pool_count = 7,
  hot_pool_count = 2,
  warm_pool_count = 3,
  insert_batch_size = 2,
})

assert(#seeded.tokens == 10)
assert(#seeded.pools == 7)
assert(#seeded.token_safety == 10)

local token_inserts = 0
local pool_inserts = 0
local safety_inserts = 0
for _, sql in ipairs(fake_catalog.queries) do
  if sql:find("INSERT INTO tokens", 1, true) then
    token_inserts = token_inserts + 1
  elseif sql:find("INSERT INTO pools", 1, true) then
    pool_inserts = pool_inserts + 1
  elseif sql:find("INSERT INTO token_safety", 1, true) then
    safety_inserts = safety_inserts + 1
  end
end

assert(token_inserts == 5, "expected 5 batched token insert statements")
assert(pool_inserts == 4, "expected 4 batched pool insert statements")
assert(safety_inserts == 5, "expected 5 batched token_safety insert statements")

local fake_vectors = { queries = {} }
function fake_vectors:query(sql)
  self.queries[#self.queries + 1] = sql
  return true
end

local counts = vector_tables.seed_static(fake_vectors, {
  tokens = seeded.tokens,
  pools = seeded.pools,
  token_embedding_dim = 8,
  pattern_embedding_dim = 6,
  insert_batch_size = 2,
})

assert(counts.tokens == 10)
assert(counts.pattern_embeddings == 7)

local embedding_updates = 0
local pattern_inserts = 0
for _, sql in ipairs(fake_vectors.queries) do
  if sql:find("UPDATE tokens SET embedding = CASE address", 1, true) then
    embedding_updates = embedding_updates + 1
  elseif sql:find("INSERT INTO pattern_embeddings", 1, true) then
    pattern_inserts = pattern_inserts + 1
  end
end

assert(embedding_updates == 5, "expected 5 batched token embedding update statements")
assert(pattern_inserts == 4, "expected 4 batched pattern embedding insert statements")
LUA
