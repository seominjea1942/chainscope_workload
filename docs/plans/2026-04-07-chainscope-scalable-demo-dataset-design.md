# Chainscope Scalable Demo Dataset Design

## Context

The current repository can already import a real anchor catalog from
`snapshot_builder/output/.../distilled_strict/` and expand it with synthetic
data through `sysbench_dex_loadgen/`.

The current real catalog used for discussion contains:

- 1,558 tokens
- 2,292 pools

The next goal is to expand this into a much larger dataset that can:

- support conference demo storytelling
- preserve enough realism for product walkthroughs
- scale toward very large prepare jobs, potentially up to 10B rows
- remain cost-efficient without depending heavily on paid Chainscope services

The design in this document focuses on a scalable data-generation system rather
than a one-off export.

## User Requirements

### Users and Goals

- The primary audience is conference demo viewers and the presenter operating
  the demo.
- The dataset must support both demo readiness and larger-scale workload
  preparation.
- If there is a trade-off, the demo must not fail.
- The system must also support smaller validation runs, such as generating
  roughly 5,000 tokens before scaling to the full target.

### Primary Scenarios

- The demo should feel active and interesting, especially on trending, event,
  and anomaly-oriented pages.
- The system should also create strong scale perception through large token and
  pool counts.
- Search, filtering, and drill-down flows should remain usable and
  self-consistent when the presenter navigates into a specific object.
- The same generation workflow should work for both small validation runs and
  very large distributed prepares.

### Edge Cases and Failure Paths

- The worst failure is a demo that looks quiet or lifeless.
- The second worst failure is a presenter drilling into a token or pool and
  discovering that the data does not support the story.
- Another important failure mode is an uncontrolled prepare process that becomes
  too slow, too expensive, or too fragile as the row count grows.
- Distributed prepare must avoid write conflicts when multiple machines write
  into the same target database.

### Constraints and Success Criteria

- Success is first measured by overall dataset scale and realistic distribution,
  not by a strict performance SLA.
- Some infrastructure cost is acceptable, including EC2 and OpenAI embedding
  cost, but the system should minimize paid dependency on Chainscope-related
  services.
- The dataset may mix real anchor data, distribution-driven expansions, and
  synthetic event overlays as long as the overall demo logic is coherent.
- The system must support deterministic shard ownership so that multiple
  machines can prepare data into the same target database safely.
- The workflow must support an incremental path:
  - small validation dataset
  - medium-scale rehearsal dataset
  - large-scale conference or benchmark dataset

### Out of Scope

- Exact 1:1 reproduction of the real Chainscope dataset
- Full chain-level verifiability for every synthetic object
- Treating all generated data as strict real-time market truth
- Forcing every token or pool to have dense historical coverage

### Open Questions or Assumptions

- This design assumes the generation framework should be reusable after the
  conference demo, not only for a single one-off event.
- This design assumes the final large-scale target writes directly into one
  shared target database rather than generating offline shards that are merged
  later.
- This design assumes shard ownership rules are acceptable if they reduce
  complexity and avoid write collisions.

## Problem Statement

The current repository already supports:

- importing a real anchor catalog
- expanding token and pool counts up to a configured minimum
- generating historical prices, swaps, events, embeddings, and auxiliary tables

However, the current generation model does not yet meet the new target because:

- expansion logic is still mostly uniform synthetic generation rather than
  distribution-driven generation
- dynamic tables scale linearly with global settings such as history length and
  candle interval
- the current seed flow uses destructive table-wide deletes that are not safe
  for distributed prepare into a shared database
- there is no explicit shard ownership model for concurrent multi-machine
  prepares

## Options Considered

### Option 1: Keep Expanding Only From Real Public Sources

Use public data sources to keep collecting real tokens and pools until the
dataset reaches the target scale.

Pros:

- Highest raw authenticity at the object level
- Minimal synthetic logic

Cons:

- Limited by API coverage, rate limits, duplication, and changing upstream data
- Hard to reproduce deterministically
- Weak control over demo-friendly hotspots and event density
- Not a good foundation for 10B-row distributed prepare

### Option 2: Pure Synthetic Expansion From the Current Catalog

Keep the current real catalog as a seed, then generate the rest of the dataset
synthetically with simple rules.

Pros:

- Lowest cost
- Highest control
- Easiest to scale

Cons:

- Highest risk of looking obviously artificial
- Search, detail pages, and trending flows may feel repetitive
- Weak realism for presenter-led drill-down

### Option 3: Real Anchors + Distribution-Driven Expansion + Hotspot Overlay

Retain a real anchor layer, learn distributions from it, expand the middle and
tail synthetically according to those distributions, and add a dedicated hotspot
overlay for trending pages and event flows.

Pros:

- Best balance of realism, scale, and controllability
- Cost-efficient
- Supports conference demo needs and larger-scale preparation
- Strong fit for distributed generation

Cons:

- More implementation complexity than the other options

### Recommendation

Choose Option 3.

It preserves real anchors where they matter, scales cheaply into large volumes,
and provides the control needed for a stable, story-driven demo.

## Recommended Dataset Shape

For the first full-scale target, use the following shape:

- `tokens`: 100,000
- `pools`: 130,000 to 160,000
- initial recommended default: 150,000 pools

The shape should preserve the sparsity patterns observed in the current real
catalog:

- most tokens should have only one or a few pools
- a smaller middle tier should have moderate coverage
- only a tiny head tier should have many pools
- some tokens should remain metadata-only without pool rows
- quote-side concentration should remain heavily skewed toward SOL and USDC

Recommended distribution targets:

- 60% to 70% of tokens with exactly 1 pool
- 20% to 25% of tokens with 2 to 3 pools
- 5% to 8% of tokens with 4 to 10 pools
- less than 1% of tokens with more than 10 pools
- 5,000 or more metadata-only tokens are acceptable in the 100k-token target
- 55% to 65% of pools quoted in SOL or wrapped SOL
- 20% to 25% of pools quoted in USDC
- the remainder distributed across USDT and a small number of other quote assets

## Data Generation Model

The generation system should explicitly separate the dataset into three layers.

### 1. Real Anchor Layer

This layer contains the imported real catalog and any low-cost future public
data refreshes.

Responsibilities:

- preserve high-confidence head objects
- support presenter drill-down
- provide realistic source distributions
- anchor DEX mix, quote mix, age bands, and pool sparsity patterns

This layer does not need to scale to the full 100k-token target.

### 2. Distribution-Driven Expansion Layer

This layer expands the middle and tail of the universe by sampling from learned
distributions rather than by uniform random generation.

Each generated token should be assigned a role such as:

- head asset
- mid-tier community token
- tail meme token
- infrastructure or thematic token
- metadata-only token

Each generated pool should then derive from role-aware distributions:

- quote asset preference
- DEX preference
- liquidity band
- volume band
- volatility band
- age band
- pool multiplicity for the token

This preserves realistic macro-shape while keeping cost under control.

### 3. Hotspot Overlay Layer

The demo must not rely on the full long tail to look active.

A dedicated hotspot overlay should define:

- hot pools
- warm pools
- cold pools
- spotlight tokens and pools used in live demos

The hotspot layer is responsible for:

- dense event flow
- active trending pages
- rich price movement for key objects
- stable presenter drill-down paths

## Dynamic Data Coverage Strategy

The largest scalability risk is not token or pool count but dynamic row volume,
especially for:

- `price_history`
- `swap_transactions`
- derived event and summary tables

The design should therefore use tiered coverage instead of full dense coverage
for every pool.

### Hot Pools

Recommended size:

- 2,000 to 3,000 pools

Recommended coverage:

- 30 days of history
- 5-minute candles
- dense swap activity
- full event generation

Purpose:

- trending pages
- anomaly narratives
- presenter walkthroughs

### Warm Pools

Recommended size:

- 15,000 to 20,000 pools

Recommended coverage:

- 3 to 7 days of history
- 30-minute or 60-minute candles
- moderate swap activity
- partial event generation

Purpose:

- search result richness
- secondary detail pages
- broader functional validation

### Cold Pools

Recommended size:

- the remaining majority of pools

Recommended coverage:

- very sparse or no full historical series
- current pool statistics
- optional sparse snapshots
- minimal swap history

Purpose:

- scale perception
- workload volume
- broad catalog coverage

This tiered strategy is what keeps large-scale prepares economically and
operationally feasible.

## Execution Model

The prepare system should be reorganized into explicit phases.

### Phase 0: Universe Build

Build a deterministic universe manifest that includes:

- all tokens
- all pools
- layer assignment
- hot or warm or cold status
- shard ownership
- generation seeds
- distribution parameters

This manifest is the contract for every later phase.

### Phase 1: Bootstrap Seed

Run once against the target database.

Responsibilities:

- create schema
- write `tokens`
- write `pools`
- write `token_safety`
- write static embeddings where appropriate
- register hotspot and warm-pool ownership metadata if needed

This phase should not generate the full dynamic workload.

### Phase 2: Shard Prepare

Run on multiple machines concurrently against the same target database.

Responsibilities per shard:

- generate local `price_history`
- generate local `swap_transactions`
- generate local shape embeddings where needed
- generate shard-local summaries
- generate shard-local event candidates

This is the primary large-scale generation phase.

### Phase 3: Global Materialize

Run after shard prepare.

Responsibilities:

- build or refresh `wallet_profiles`
- build or refresh `pool_stats_live`
- build or refresh `defi_events`
- build or refresh `performance_metrics`
- build or refresh `pool_snapshots`
- build or refresh `event_templates`
- build or refresh `api_cache`

Whenever practical, this phase should merge shard-level summaries instead of
rescanning the full raw fact tables.

### Phase 4: Demo Polish

This phase is specifically for presentation readiness.

Responsibilities:

- select spotlight tokens and pools
- ensure those objects have rich history and event coverage
- ensure trending pages remain active
- ensure search and drill-down flows do not fall into sparse cold objects

## Sharding Strategy

The primary shard dimension should be `pool`.

Recommended shard key:

- `pool_home_shard = hash(pool_address) % shard_count`

Reasons:

- the largest fact tables are pool-centered
- pool sharding balances history and swap generation naturally
- most dynamic generation is local to pool behavior
- it minimizes cross-machine coupling

### Table Ownership Model

Tables that should be written by pool shard:

- `price_history`
- `swap_transactions`
- `pattern_shape_embeddings`
- shard-local event candidates
- shard-local pool summaries

Tables that should be generated once during bootstrap:

- `tokens`
- `pools`
- `token_safety`
- base embeddings that are independent of fact generation

Tables that may require global merge or coordination:

- `wallet_profiles`
- `pool_stats_live`
- `defi_events`
- `performance_metrics`
- `pool_snapshots`
- `event_templates`
- `api_cache`

## Wallet Model

For scalability, most wallets should remain shard-local.

Recommended rule:

- each shard uses its own main wallet population for swap generation
- a very small global whale set may participate across shards if needed for
  realism

This keeps most wallet aggregation local while still allowing a small amount of
cross-market behavior for realism.

## Idempotency and Rerun Requirements

The current single-node seed flow performs table-wide deletes and assumes
exclusive ownership of the target database. That is not safe for distributed
prepare.

The distributed design must enforce the following rules:

- no shard-mode table-wide `DELETE FROM`
- each worker may only write rows that belong to its owned shard space
- rerunning one shard must not require full-cluster regeneration
- dynamic rows should have deterministic ownership and, when necessary,
  deterministic keys
- global materialization should be restartable without forcing fact-table
  regeneration

Practical implications for implementation:

- fact tables should support shard-safe overwrite or replay behavior
- global summaries should be derived from shard summaries when possible
- shared tables should use ownership-aware upsert or two-phase materialization
  instead of naive full refreshes

## Small-Scale Validation Mode

The same system must support a much smaller validation run before the large
target is attempted.

Recommended validation shape:

- 5,000 tokens
- 7,000 to 8,000 pools
- limited hot-pool set
- 1 to 2 machines
- modest dynamic row budget

Validation objectives:

- verify distribution quality
- verify demo liveliness
- verify search and drill-down consistency
- verify shard-safe writing into a shared database
- verify rerun behavior for a failed shard

## Path Toward 10B Rows

Reaching 10B rows should come from controlled fact expansion, not from forcing
every pool to carry full dense history.

Recommended path:

1. Validate the universe model at 5,000 tokens.
2. Rehearse distributed shard prepare at medium scale.
3. Expand to 100,000 tokens and 130k to 160k pools.
4. Increase fact volume through:
   - more hot and warm pools
   - longer history for selected tiers
   - denser swaps for selected tiers
   - more shards and more machines
5. Keep cold pools sparse so total cost remains manageable.

This is how the system can grow toward 10B rows without requiring a fully dense
history for the entire long tail.

## Acceptance Criteria

### Scale Acceptance

- target token count reached
- target pool count reached
- configured hot, warm, and cold pool counts reached

### Distribution Acceptance

- pool-per-token distribution stays within configured bands
- quote-asset concentration stays within configured bands
- DEX mix stays within configured bands
- metadata-only token share stays within configured bands

### Demo Acceptance

- trending and event pages remain active and non-empty
- presenter-selected spotlight objects always have enough supporting data
- search and drill-down produce coherent results

### Operational Acceptance

- small validation mode completes successfully
- shard prepare can write safely into one shared target database
- failed shard reruns do not require global resets
- the pipeline can scale by adding shards and workers

## Risks and Mitigations

### Risk: The generated data still looks synthetic

Mitigation:

- learn and enforce real distributions from anchor data
- preserve a real head layer
- explicitly curate spotlight objects

### Risk: Dynamic row counts explode too early

Mitigation:

- use hot, warm, and cold coverage tiers
- avoid dense full-history generation for the long tail

### Risk: Distributed writers collide in the same target database

Mitigation:

- deterministic shard ownership
- no full-table deletes in shard mode
- ownership-aware overwrite or merge semantics

### Risk: Global derived tables become too expensive

Mitigation:

- materialize shard summaries first
- merge summaries rather than scanning all raw facts whenever possible

## Testing Strategy

The implementation plan should include at least the following validation layers:

- unit tests for distribution assignment and shard ownership
- deterministic snapshot tests for small universe builds
- shard-safety integration tests against a shared target database
- rerun tests for failed or partial shard prepares
- demo-readiness checks for spotlight objects and event density

## Final Recommendation

Implement a reusable scalable generation pipeline based on:

- real anchor catalog import
- distribution-driven universe expansion
- hotspot overlay for demo-facing activity
- pool-based shard ownership
- phased execution for bootstrap, shard prepare, and global materialization

This design satisfies the current conference demo requirement while also
providing a realistic path toward much larger distributed prepares and eventual
10B-row workloads.
