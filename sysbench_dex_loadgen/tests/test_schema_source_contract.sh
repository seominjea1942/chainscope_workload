#!/usr/bin/env bash
set -euo pipefail

grep -q '`created_at` timestamp(3) DEFAULT CURRENT_TIMESTAMP(3)' sysbench_dex_loadgen/schema.sql
grep -q 'KEY `idx_created_at` (`created_at`)' sysbench_dex_loadgen/schema.sql
