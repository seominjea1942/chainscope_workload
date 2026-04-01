#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$ROOT_DIR/tests/fixtures/external_catalog"

lua - "$ROOT_DIR" "$FIXTURE_DIR" <<'LUA'
local root = arg[1]
local fixture_dir = arg[2]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local external_catalog = require("external_catalog")
local catalog = external_catalog.load(fixture_dir)

assert(#catalog.tokens == 4)
assert(#catalog.pools == 3)
assert(catalog.manifest.schema_version == "solana-dex-catalog.v1")
assert(catalog.tokens[1].logo_uri ~= nil)
assert(catalog.pools[1].dex_id ~= nil)
LUA

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cp "$FIXTURE_DIR"/catalog_tokens.json "$tmpdir/"
cp "$FIXTURE_DIR"/catalog_pools.json "$tmpdir/"
cp "$FIXTURE_DIR"/manifest.json "$tmpdir/"

python3 - "$tmpdir/manifest.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
payload = json.loads(path.read_text())
payload["schema_version"] = "solana-dex-catalog.v999"
path.write_text(json.dumps(payload, indent=2) + "\n")
PY

set +e
schema_output="$(lua - "$ROOT_DIR" "$tmpdir" 2>&1 <<'LUA'
local root = arg[1]
local fixture_dir = arg[2]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local external_catalog = require("external_catalog")
external_catalog.load(fixture_dir)
LUA
)"
schema_status=$?
set -e

test "$schema_status" -ne 0
grep -q "unsupported catalog schema_version" <<<"$schema_output"

cp "$FIXTURE_DIR"/manifest.json "$tmpdir/"

python3 - "$tmpdir/catalog_pools.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
payload = json.loads(path.read_text())
payload[0]["token_base_address"] = "missing-token"
path.write_text(json.dumps(payload, indent=2) + "\n")
PY

set +e
reference_output="$(lua - "$ROOT_DIR" "$tmpdir" 2>&1 <<'LUA'
local root = arg[1]
local fixture_dir = arg[2]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local external_catalog = require("external_catalog")
external_catalog.load(fixture_dir)
LUA
)"
reference_status=$?
set -e

test "$reference_status" -ne 0
grep -q "catalog pool references missing token" <<<"$reference_output"

cp "$FIXTURE_DIR"/catalog_tokens.json "$tmpdir/"
cp "$FIXTURE_DIR"/catalog_pools.json "$tmpdir/"
cp "$FIXTURE_DIR"/manifest.json "$tmpdir/"

python3 - "$tmpdir/catalog_tokens.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
payload = json.loads(path.read_text())
payload[0].pop("is_quote", None)
payload[0].pop("price_seed_usd", None)
path.write_text(json.dumps(payload, indent=2) + "\n")
PY

lua - "$ROOT_DIR" "$tmpdir" <<'LUA'
local root = arg[1]
local fixture_dir = arg[2]
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lib/?.lua",
  package.path,
}, ";")

local external_catalog = require("external_catalog")
local catalog = external_catalog.load(fixture_dir)
assert(catalog.tokens[1].address == "quote-usdc")
LUA
