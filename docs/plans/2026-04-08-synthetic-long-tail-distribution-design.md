# Synthetic Long-Tail Distribution Design

## Context

The current workload can seed imported pools from a real catalog and expand the
dataset with synthetic pools up to the configured `pool_count`. That expansion
does not currently follow a Solana-style long-tail market shape. Synthetic pool
liquidity is coupled to token `price_seed_usd`, which can create unrealistic
outliers and makes the final workload drift away from a credible DEX screener
distribution.

The target behavior for this design is:

- preserve imported pool values exactly as they come from the external catalog
- apply a configurable long-tail model only to synthetic pools
- make liquidity, 24h volume, historical swaps, and live workload all align to
  the same synthetic long-tail model
- allow some synthetic pools to enter the global top tier when the mixed market
  shape supports it

## Goals

- Add a configurable long-tail pool distribution model for synthetic pools.
- Keep `--catalog-path` imported pools unchanged row-for-row.
- Make synthetic `liquidity_usd`, `volume_24h`, transaction counters, and
  workload weights consistent with one shared model.
- Support different `pool_count` values while approximating the same market
  shape by ratio rather than hard-coded counts.
- Keep the existing legacy behavior available as an explicit compatibility mode.

## Non-Goals

- Rewriting imported pool liquidity, volume, or price data.
- Matching an exact whole-dataset bucket shape when imported pools materially
  distort the combined distribution.
- Modeling every real Solana market microstructure detail.
- Changing token import semantics or external catalog validation.

## User-Facing Contract

### Model Scope

- Imported pools remain unchanged.
- Synthetic pools use the long-tail model.
- Full-dataset distribution is expected to be close to the target, but only the
  synthetic cohort is strictly governed by the configured distribution contract.

### CLI Surface

Add:

- `--pool-distribution-model=legacy|long_tail`
- `--long-tail-config=/absolute/or/relative/path.json`

Default behavior:

- `legacy` preserves current behavior.
- `long_tail` enables the new synthetic-only long-tail generator.
- If `--long-tail-config` is not provided, a built-in preset
  `solana_dex_v1` is used.

### Built-In Preset: `solana_dex_v1`

The default preset defines synthetic pool buckets by ratio and liquidity range:

- `elite`: `ratio=0.00125`, liquidity in `[10M, 500M]`
- `upper`: `ratio=0.0125`, liquidity in `[1M, 10M]`
- `mid`: `ratio=0.125`, liquidity in `[100K, 1M]`
- `tail`: remaining pools, liquidity in `[500, 100K]`

Each bucket uses log-scale sampling plus small deterministic jitter so rows are
not flat within the same band.

## Design

### 1. Shared Synthetic Distribution Builder

Introduce a shared builder module that computes synthetic pool market metrics
independently from token price:

- bucket assignment for each synthetic pool
- sampled `liquidity_usd`
- sampled turnover multiplier for `volume_24h`
- derived transaction counts and activity weights
- deterministic seeds so the same config produces stable output

This builder becomes the single source of truth for synthetic pool generation
across:

- catalog/bootstrap path
- universe build path
- live fallback path when no database pools are loaded

This removes the current duplication between `catalog.lua`, `universe.lua`, and
`history.lua`.

### 2. Bucket Allocation

Synthetic bucket counts are computed from the number of synthetic pools, not the
total pool count:

1. Determine `synthetic_pool_count = final_pool_count - imported_pool_count`.
2. Multiply by configured bucket ratios.
3. Apply deterministic rounding with a remainder pass so counts add up exactly.
4. Fill the remaining pools into the tail bucket.

This keeps imported pools outside the synthetic contract and ensures the bucket
math scales across `pool_count` values.

### 3. Liquidity Sampling

For each synthetic bucket:

- sample liquidity using `log-uniform(min, max)`
- apply deterministic per-pool jitter from the synthetic index
- optionally bias the first few rows within the bucket upward so the head does
  not look too flat

Liquidity generation is decoupled from token price. Token price still affects
pool price presentation, but not the synthetic market size tier.

### 4. Volume and Activity Derivation

Synthetic `volume_24h` is generated from liquidity using bucket-specific
turnover ranges:

- `elite`: lower turnover, larger absolute size
- `upper`: moderate turnover
- `mid`: medium-to-high turnover
- `tail`: low turnover with large variance

Then derive:

- `volume_6h`, `volume_1h`, `volume_5m`
- `txns_24h_buys/sells`, `txns_1h_buys/sells`, `txns_5m_buys/sells`
- `heat_score`
- `volatility_hint`
- `workload_weight`

The current swap picker should prefer `workload_weight` when present. Imported
pools can keep their current inferred weighting logic; synthetic pools get a
model-driven weight.

### 5. Mixed Imported + Synthetic Behavior

When `--catalog-path` is used:

- imported pools are normalized and inserted unchanged
- synthetic pools are appended until the configured minimum target is reached
- the mixed dataset is ranked naturally by real imported values plus synthetic
  modeled values

Some synthetic pools may enter the combined head of the market. This is allowed
by design because the goal is a credible full screener, not a strict imported
dominance rule.

### 6. Legacy Compatibility

`legacy` mode keeps the current generator intact so existing workflows remain
stable while the new model is introduced incrementally.

## Configuration Schema

The long-tail config file should support:

```json
{
  "preset": "solana_dex_v1",
  "buckets": [
    {
      "name": "elite",
      "ratio": 0.00125,
      "liquidity_min": 10000000,
      "liquidity_max": 500000000,
      "turnover_min": 0.04,
      "turnover_max": 0.20
    },
    {
      "name": "upper",
      "ratio": 0.0125,
      "liquidity_min": 1000000,
      "liquidity_max": 10000000,
      "turnover_min": 0.05,
      "turnover_max": 0.30
    },
    {
      "name": "mid",
      "ratio": 0.125,
      "liquidity_min": 100000,
      "liquidity_max": 1000000,
      "turnover_min": 0.08,
      "turnover_max": 0.45
    },
    {
      "name": "tail",
      "ratio": 0.86125,
      "liquidity_min": 500,
      "liquidity_max": 100000,
      "turnover_min": 0.00,
      "turnover_max": 0.15
    }
  ]
}
```

Validation rules:

- ratios must be positive
- liquidity ranges must be ordered and non-overlapping in intent
- turnover bounds must be non-negative and ordered
- the sum of non-tail ratios must be `< 1`
- exactly one tail bucket consumes the remainder

## Data Flow Changes

### Build / Bootstrap

- resolve distribution config
- determine imported and synthetic pool cohorts
- generate synthetic metrics from the long-tail builder
- write unified pools into `pools`

### Historical Prepare

- load pools from DB as today
- use `workload_weight` if available to build the weighted picker
- preserve imported pool realism while giving synthetic pools the modeled
  activity concentration

### Live Workload

- when DB pools exist, use persisted metrics
- when falling back to in-memory live pools, use the same long-tail generator in
  `long_tail` mode rather than the current linear liquidity sequence

## Testing Strategy

### Unit / Logic Tests

- config parsing and validation
- bucket count rounding for several `pool_count` values
- liquidity range enforcement per bucket
- deterministic generation for fixed seed/config
- imported pool passthrough invariants

### Integration Tests

- synthetic-only generation under `long_tail`
- mixed imported + synthetic generation with `--catalog-path`
- validation profile checks at large scale
- live fallback generation checks

### Distribution Assertions

Synthetic cohort assertions:

- bucket counts are within deterministic expected counts
- each bucket stays within its configured liquidity band
- synthetic top 1% owns a majority of synthetic liquidity and volume

Mixed dataset assertions:

- imported pool rows are unchanged
- synthetic rows are appended only when needed
- combined ranking remains reproducible

## Risks

- A rigid bucket model can look too artificial if jitter is too small.
- Imported market anomalies can still dominate the combined distribution.
- If workload weighting and table metrics drift apart, the screener and swap
  stream can tell different stories.

## Mitigations

- Use log-scale sampling and deterministic jitter within buckets.
- Treat synthetic cohort metrics as the strong acceptance boundary.
- Centralize synthetic market metric generation in one shared module.
- Keep `legacy` mode available until the new model is verified.

## Rollout Plan

1. Add config parsing and validation.
2. Implement the shared synthetic long-tail builder.
3. Wire it into universe/catalog generation.
4. Wire workload weighting to the new derived metrics.
5. Add tests for synthetic-only and imported+synthetic paths.
6. Keep `legacy` as the default until verification is complete, then decide
   whether to flip the default in a later change.
