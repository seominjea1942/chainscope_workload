# Data Requirements

This note captures the main gaps that were observed between the generated
dataset and the application-facing `chainscope` contract.

## Current Requirements

1. `wallet_profiles` must expose `buy_count`, `sell_count`, `pools_traded`,
   and `avg_trade_size`, because the current application and workload logic
   depend on those columns.
2. Embedding columns should have a clear storage contract. Using JSON instead
   of `VECTOR(N)` leaves the intended query path ambiguous, especially for
   TiDB-native vector functions such as `VEC_COSINE_DISTANCE()`.
3. The schema must distinguish between different embedding families:
   `tokens.embedding` is a 1536-dimensional semantic embedding, while
   `pattern_embeddings` and `pattern_shape_embeddings` are deterministic
   32-dimensional numeric vectors derived from pool metrics and OHLCV data.
4. `pool_stats_live` should cover the full pool universe. Partial coverage
   makes otherwise valid pools look incomplete in search and detail views.
5. `defi_events` should preserve better data diversity. Repeated descriptions,
   wallets, and value patterns make the demo feed look synthetic in the wrong
   way.
6. `defi_events.event_type` should cover the product-facing vocabulary,
   including `liquidity_add`, `liquidity_remove`, `new_pool`, `swap`, and
   `smart_money`, rather than collapsing onto only a narrow subset.
