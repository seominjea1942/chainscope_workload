#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/universe.json"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path
local external_catalog = require("external_catalog")
local universe = require("universe")

local imported = external_catalog.load("sysbench_dex_loadgen/tests/fixtures/external_catalog")
local cfg = {
  token_count = 5000,
  pool_count = 8000,
  hot_pool_count = 200,
  warm_pool_count = 1200,
  shard_count = 2,
  seed = 42,
}

local out = universe.build(imported, cfg)
assert(#out.tokens == 5000)
assert(#out.pools == 8000)
assert(out.manifest.pool_tiers.hot == 200)
assert(out.manifest.pool_tiers.warm == 1200)
assert(out.manifest.shard_count == 2)
print("ok")
EOF

grep -q '^ok$' "$tmpdir/universe.json"
