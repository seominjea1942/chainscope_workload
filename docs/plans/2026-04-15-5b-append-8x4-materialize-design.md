# 5B Append 8x4 Materialize Design

**Context**

The current `chainscope_formal` dataset needs to grow from its current row
count to a formal `5B` checkpoint. The user wants to use `8` EC2 workers with
`8 vCPU / 16 GiB` each, run `4` logical shards per host, and then run one
final `materialize` pass so derived tables match the new checkpoint.

The current code path already includes the required append-safety changes:

- `swap_transactions` shard-prepare writes are now pure `INSERT`
- append progress is recorded in metadata tables, not business tables
- shard ownership is protected by append leases
- retryable insert failures shrink batch size automatically
- materialize can resume from checkpoint and a new `run_id` no longer skips
  live substages just because old tables already contain rows

**Goal**

Reach `5,000,000,000` total rows using append-only `swap_transactions` growth,
without rerunning `bootstrap` or regenerating `price_history`, then run
`materialize` on the final successful append `run_id`.

**Requirements**

- Use exactly `8` EC2 workers for the main append round
- Each worker carries `4` logical shards
- Keep `shard-count=32`
- Use a fresh `run_id` for every append round
- Use table counts, not checkpoint estimates, to decide remaining gap
- Keep operator babysitting low by relying on append-ledger recovery and
  automatic batch shrinking
- After append completes, run one final `materialize`

**Non-Goals**

- No rerun of `bootstrap`
- No rerun of `price_history`
- No changes to business-table schema
- No attempt to make one append round hit `5B` exactly by estimate alone

## Options Considered

### Option 1: One full append round directly to 5B

Run one `32`-shard append round sized to the full gap, then run
`materialize`.

Pros:

- fastest path when the estimate is good
- operationally simple

Cons:

- final row count can drift slightly from the exact target
- if the result lands slightly short, another ad hoc rerun is still needed

### Option 2: Main append round plus a small top-up round

Run one main `32`-shard append round to close almost all of the gap, recount the
tables, then run a small second append round with a new `run_id` only if the
table count is still below `5B`.

Pros:

- exact target is driven by real table counts, not estimates
- preserves the current `materialize` contract because every append round still
  completes all `32` logical shards
- keeps the final state easy to explain operationally

Cons:

- may need a short second append round

### Option 3: Two sequential half-rounds of 16 shards each

Reduce concurrency and run two waves.

Pros:

- lowest instantaneous pressure on TiDB

Cons:

- longest total runtime
- unnecessary given the current append-ledger recovery and batch shrink logic

## Chosen Approach

Use **Option 2**.

Run one main append round across `8` hosts and `32` logical shards. Recount the
tables after completion. If the result is still below `5B`, run one small
top-up round with a fresh `run_id`, still across all `32` logical shards. Run
`materialize` on the last append `run_id` that reaches the target.

This keeps the data path aligned with the current code:

- shard-prepare append recovery is keyed by `run_id + shard_id`
- materialize readiness requires all shards for a `run_id` to be completed
- final target acceptance is based on actual table counts

## Execution Topology

### Logical topology

- fixed `shard-count=32`
- shard IDs stay `0..31`
- each host runs `4` shard workers

### Host-to-shard mapping

Use an interleaved mapping so hotspots are less likely to stack on one host:

- host 1: `0,8,16,24`
- host 2: `1,9,17,25`
- host 3: `2,10,18,26`
- host 4: `3,11,19,27`
- host 5: `4,12,20,28`
- host 6: `5,13,21,29`
- host 7: `6,14,22,30`
- host 8: `7,15,23,31`

### Process model

Each shard runs as one independent `nohup` process launched by
`sysbench_dex_loadgen/tools/run_shard_bundle.sh`.

The design intentionally does not use a long-running systemd service for shard
prepare. That avoids accidental restarts after host reboot and keeps stop/start
 control explicit.

## Data Flow

### Step 1: Capture a fresh baseline

Before provisioning or launching workers:

- recount `swap_transactions`
- recount total rows across major tables
- record logical row storage estimates
- record prepare and materialize checkpoints already present

This baseline is the only source of truth for the new gap to `5B`.

### Step 2: Main append round

Run a fresh append `run_id` with:

- `phase=shard-prepare`
- `resume-from=swaps`
- `shard-count=32`
- `swap-count=<main-round-target>`

The current append path:

- claims work through append-ledger metadata tables
- writes pure `INSERT` batches into `swap_transactions`
- reconciles leftover claimed batches on restart
- shrinks batch size automatically after retryable failures

### Step 3: Recount to decide whether top-up is needed

After all `32` shards report `completed`, recount real table rows.

If total rows are still below `5B`, compute the exact remaining gap and run a
small second append round with a new `run_id`.

### Step 4: Final materialize

Run `phase=materialize` on the **last append run that actually reaches the
target**.

Rules:

- if the main append round reaches `5B`, materialize uses the main round
  `run_id`
- if a top-up round is needed, materialize uses the top-up round `run_id`

This matches the current `prepare_state.ensure_materialize_ready(...)`
requirement that a materialize run must reference a `run_id` whose shard
prepare progress is complete across all shards.

## Operational Safeguards

### Append correctness

- every append round must use a brand-new `run_id`
- never run the same `run_id + shard_id` on two hosts at the same time
- treat `indeterminate` append-ledger rows as a hard stop

### Failure handling

- retryable insert failures are allowed to shrink batch size automatically
- failed shards are resumed individually
- successful shards are never restarted just because another shard failed
- `resume-from=swaps` remains the recovery entrypoint for shard reruns

### Materialize correctness

- materialize runs only after append is complete
- a new materialize `run_id` is not used; the final append `run_id` is reused
- existing live tables are not trusted as completion evidence for a brand-new
  run

## Canary Strategy

Before launching all `8` hosts, run a canary on `1` host with its assigned `4`
shards for about `10-15` minutes.

Canary must prove:

- shard workers stay alive
- append-ledger rows move from `claimed` to `committed`
- no early `indeterminate` batches appear
- retry/shrink behavior, if triggered, is bounded and not pathological

If the canary is clean, release the remaining `7` hosts.

## Parameter Strategy

### Main append round

Use the existing large-load settings as the starting point:

- `insert-batch-size=50000` in the shard command line
- append-ledger execution starts each claimed batch at `10000`
- minimum retry floor is `1000`

This keeps nominal throughput high while allowing automatic shrink on
retryable insert pressure.

### Top-up round

Use the same `32`-shard topology and the same command structure, but set
`swap-count` only to the remaining row gap. The round can therefore be much
shorter while still satisfying the `32/32 completed` materialize prerequisite.

## Expected Runtime

Assuming the current code path and `8 x 8c16g` workers:

- baseline, sync, test, and canary: about `1-2h`
- main append round: about `12-18h`
- optional top-up round: about `0.5-2h`
- final materialize on one host: about `6-10h`

Total expected wall-clock time:

- without top-up: about `19-30h`
- with top-up: about `20-32h`

## Success Criteria

- table counts show total rows are at least `5,000,000,000`
- `swap_transactions` shows monotonic net-new growth during append
- `price_history` is not rerun
- the final append `run_id` has `32/32` shard rows in `completed`
- append-ledger has no residual `indeterminate` rows
- materialize checkpoints finish in `completed`
- final validate step passes or any accepted skipped checks are explicitly
  recorded

## Operator Records

This run must write operator evidence under `record/` and `local-run-records/`,
including:

- baseline SQL snapshots
- EC2 inventory and host-to-shard mapping
- rollout commands
- canary notes
- append progress snapshots
- top-up decision notes
- materialize start, retry, and completion records
