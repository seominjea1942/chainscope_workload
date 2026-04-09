# Chainscope Workload Data Quality Verification

This note maps each colleague-reported issue to the implemented change and the verification path that now guards it.

| Colleague Issue | Fix | Verification |
| --- | --- | --- |
| `wallet_profiles` missing `buy_count`, `sell_count`, `pools_traded`, `avg_trade_size` | aligned executable schema and derivation logic to the target wallet profile contract | `bash sysbench_dex_loadgen/tests/test_schema_contract_alignment.sh`; `bash sysbench_dex_loadgen/tests/test_derived_tables.sh` |
| embedding columns end up as `JSON` rather than native `VECTOR(N)` | portable mode remains local-only fallback; live vector validation now checks `tokens.embedding`, `pattern_embeddings.embedding`, and `pattern_shape_embeddings.embedding` on TiDB Cloud | `bash sysbench_dex_loadgen/tests/test_vector_companion_tables.sh`; `bash sysbench_dex_loadgen/tests/test_vector_live_prepare.sh` |
| token embeddings, behavior embeddings, and shape embeddings were semantically mixed together | added explicit token embedding modes and kept pattern vectors deterministic/local | `bash sysbench_dex_loadgen/tests/test_token_embedding_modes.sh`; `bash sysbench_dex_loadgen/tests/test_vector_live_prepare.sh` |
| `pool_stats_live` covered only part of the pool universe | changed derivation to emit one row per pool with zero-valued stats when no recent swaps exist | `bash sysbench_dex_loadgen/tests/test_pool_stats_live.sh` |
| `defi_events` had very low diversity and only covered a tiny set of pools and types | rebuilt event generation around multi-source quotas, full enum coverage, per-pool limits, and description variation | `bash sysbench_dex_loadgen/tests/test_event_diversity.sh`; `bash sysbench_dex_loadgen/tests/test_derived_tables.sh` |
| `defi_events` contained invalid or blank event types | validator and tests now explicitly fail on blank `event_type` values | `bash sysbench_dex_loadgen/tests/test_event_diversity.sh`; `bash sysbench_dex_loadgen/tests/test_derived_tables.sh` |
| DEX names split by casing, `swap_transactions.created_at` disappeared, and imported pools could keep zero metrics | canonicalized known DEX names at the generator source, restored the executable `swap_transactions.created_at TIMESTAMP(3)` plus `idx_created_at`, and added deterministic price/liquidity/volume guardrails for imported and synthetic pools | `bash sysbench_dex_loadgen/tests/test_schema_source_contract.sh`; `bash sysbench_dex_loadgen/tests/test_universe_build.sh`; `bash sysbench_dex_loadgen/tests/test_external_catalog_seed.sh` |
| pathological pool prices could collapse generated swap amounts to true zero | clamped demo pool prices into a bounded range and enforced a minimum positive asset amount in both seeded and live swap generation | `bash sysbench_dex_loadgen/tests/test_history_guardrails.sh`; `bash sysbench_dex_loadgen/tests/test_swap_seed.sh`; `bash sysbench_dex_loadgen/tests/test_live_workload.sh` |

## TiDB Cloud Note

The tested local `sysbench 1.0.20` binary cannot establish TLS to the TiDB Cloud endpoint from this environment and fails with:

```text
error 2026: TLS/SSL error: No such file or directory (2)
```

For that reason, TiDB Cloud vector verification uses the MySQL CLI to apply the live schema and perform real vector writes on the target cluster.
