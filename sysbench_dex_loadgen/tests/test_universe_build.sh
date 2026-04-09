#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cp sysbench_dex_loadgen/tests/fixtures/external_catalog/manifest.json "$tmpdir/manifest.json"
cp sysbench_dex_loadgen/tests/fixtures/external_catalog/catalog_tokens.json "$tmpdir/catalog_tokens.json"
cp sysbench_dex_loadgen/tests/fixtures/external_catalog/catalog_pools.json "$tmpdir/catalog_pools.json"

python3 - "$tmpdir/catalog_pools.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
payload = json.loads(path.read_text())
payload[0]["dex_id"] = "raydium"
payload[0]["price_usd"] = 0
payload[0]["liquidity_usd"] = 0
payload[0]["volume_24h"] = 0
payload[1]["dex_id"] = "Pumpfun"
payload[1]["price_usd"] = 999999
payload[1]["liquidity_usd"] = None
payload[1]["volume_24h"] = None
path.write_text(json.dumps(payload, indent=2) + "\n")
PY

export TEST_FIXTURE_DIR="$tmpdir"

lua <<'EOF' >"$tmpdir/universe.json"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path
local external_catalog = require("external_catalog")
local universe = require("universe")

local imported = external_catalog.load(os.getenv("TEST_FIXTURE_DIR"))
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
assert(out.pools[1].dex == "Raydium")
assert(out.pools[2].dex == "Pumpfun")
assert(out.pools[1].price_usd > 0 and out.pools[1].price_usd <= 500)
assert(out.pools[1].liquidity_usd > 0)
assert(out.pools[1].volume_24h > 0)
assert(out.pools[2].price_usd > 0 and out.pools[2].price_usd <= 500)
assert(out.pools[2].liquidity_usd > 0)
assert(out.pools[2].volume_24h > 0)
for _, pool in ipairs(out.pools) do
  assert(pool.price_usd > 0 and pool.price_usd <= 500, "price_usd guardrail violated")
end
print("ok")
EOF

grep -q '^ok$' "$tmpdir/universe.json"
