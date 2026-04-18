#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local synthetic_identity = require("synthetic_identity")

local first = synthetic_identity.transaction_signature(
  "swap",
  "prepare-100237-129731-10b-32s-30d-5m-20260411:24:19396763"
)
local second = synthetic_identity.transaction_signature(
  "swap",
  "prepare-100237-129731-5b-32s-30d-5m-20260414:22:3617196"
)

assert(
  first ~= second,
  "transaction_signature must not collide for distinct salts"
)

print("ok")
EOF
