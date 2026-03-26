# Sysbench DEX Load Generator vs `chainscope_sysbench`

## Purpose

This document explains the practical differences between:

- the existing reference project `chainscope_sysbench/`
- the newly designed standalone Sysbench DEX load generator

The goal is to clarify which one is better for which job.

## Short Answer

- If the goal is to get a working database workload quickly, `chainscope_sysbench` is better.
- If the goal is to seed all target tables, make the dataset look like a coherent DEX market, and keep it moving during a demo, the new standalone design is better.

For the approved demo-focused requirements in this workspace, the new standalone design is the better choice.

## Core Difference

### `chainscope_sysbench`

The existing reference focuses on:

- mixed read/write workload simulation
- query-shape simulation
- batch inserts and periodic updates
- database pressure generation

It is closer to a benchmark-oriented workload tool.

### New standalone design

The new design focuses on:

- generating a coherent DEX-like data world
- seeding all required tables in a dependency-aware order
- deriving downstream tables from upstream facts
- keeping rankings, events, swaps, and prices visibly moving during a demo
- validating that the generated world makes sense

It is closer to a demo-oriented data and traffic generator.

## Implementation Differences

### 1. Design center

`chainscope_sysbench` is centered on workload behavior:

- prepare some data
- run mixed traffic
- simulate pressure

The new design is centered on data consistency first:

- build market skeleton
- build history from that skeleton
- derive profiles and events from the history
- run live traffic on top

### 2. Table coverage

`chainscope_sysbench` currently seeds:

- `tokens`
- `pools`
- `swap_transactions`
- `defi_events`
- `performance_metrics`
- `token_safety`
- `wallet_profiles`

It does not currently cover `price_history`, which is one of the required target tables.

The new design explicitly covers all required target tables:

- `tokens`
- `pools`
- `swap_transactions`
- `wallet_profiles`
- `token_safety`
- `defi_events`
- `price_history`

### 3. Data dependency model

`chainscope_sysbench` mostly uses independent random generation per table.

That is fine for pressure, but weaker for business realism:

- token rows and pool token references are not strongly modeled as one connected catalog
- swaps are not tightly constrained by pool personas and candle history
- events and wallet profiles are not primarily derived from earlier generated facts

The new design uses a dependency-aware generation order:

1. `tokens`
2. `pools`
3. `token_safety`
4. `price_history`
5. `swap_transactions`
6. `wallet_profiles`
7. `defi_events`

That makes it easier to explain why the data looks the way it does.

### 4. Realism model

`chainscope_sysbench` uses generalized randomness:

- random symbols
- random addresses
- random prices
- random volumes
- random event inserts

The new design uses constrained generation:

- token tiers
- pool heat tiers
- quote-token preference
- head, middle, and long-tail distribution
- candle history tied to pool personas
- swap generation tied to pool heat and candle price
- wallet and event derivation tied to swap history

### 5. Operator experience

`chainscope_sysbench` already has runnable scripts and a straightforward interface. That is its biggest strength.

The new design adds operator-facing structure:

- profiles such as `tiny`, `demo`, `target`, `large`
- parameter override model
- dry-run support
- validation summary
- troubleshooting guidance
- detailed configuration documentation

### 6. Live phase intent

`chainscope_sysbench` live traffic is mainly about workload shape and pressure.

The new design's live phase is also about demo visibility:

- top pools should keep changing
- recent swaps should keep growing
- event ticker should stay active
- price charts should keep moving without looking random

## Pros and Cons

## `chainscope_sysbench` Pros

- Already exists and can be used immediately as a reference.
- Strong fit for database workload simulation.
- Simpler mental model.
- Good for experimenting with read/write ratios and batch sizes.
- Better if the main question is "how does the database behave under load?"

## `chainscope_sysbench` Cons

- Not designed around all target tables.
- Weaker internal business consistency.
- More likely to produce data that is large but not narratively convincing.
- Fewer operator-facing safety rails and validation outputs.
- Less aligned with the approved demo-first requirements.

## New standalone design Pros

- Directly aligned with the approved requirements.
- Covers all required tables.
- Better internal consistency across tables.
- Better support for demo storytelling.
- Stronger parameterization for scale and visible live movement.
- Includes validation, failure handling, and operator documentation.

## New standalone design Cons

- Higher implementation cost.
- More logic to maintain.
- Seed phase will likely be heavier and slower than simple random insertion.
- Overkill if the only goal is quick pressure generation.

## Which One Is Better

### Better for benchmark-first work

Choose `chainscope_sysbench` when:

- you want something simple and quick
- you mainly care about database pressure
- you want to test query mix and write throughput
- business realism is secondary

### Better for demo-first work

Choose the new standalone design when:

- you need all required tables populated
- you need the data to look connected and explainable
- you need live motion during a demo
- you want parameterized scale and validation
- you want a documented operator workflow

## Final Recommendation

Treat `chainscope_sysbench` as a useful reference prototype, not the final target.

For the current approved requirements in this workspace, the better implementation target is the new standalone Sysbench DEX load generator described in:

- `docs/plans/2026-03-26-sysbench-dex-load-generator-design.md`
- `docs/plans/2026-03-26-sysbench-dex-load-generator-config-guide.md`
- `docs/plans/2026-03-26-sysbench-dex-load-generator.md`

The practical split is:

- reuse ideas from `chainscope_sysbench`
- do not inherit its design constraints as the final architecture
