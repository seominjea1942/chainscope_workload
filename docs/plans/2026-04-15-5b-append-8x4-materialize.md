# 5B Append 8x4 Materialize Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Append the current `chainscope_formal` dataset to at least `5B` rows with `8` EC2 workers carrying `32` logical shards, then run `materialize` on the final append `run_id`.

**Architecture:** Reuse the existing append-ledger shard-prepare path with a fixed `32`-shard topology, launch `4` shard workers per host, recount tables after the main round, optionally run one small top-up round with a fresh `run_id`, then run one single-host `materialize` using the final append `run_id`.

**Tech Stack:** TiDB Cloud over MySQL protocol, AWS EC2, `sysbench` Lua prepare/materialize scripts, append-ledger metadata tables, `run_shard_bundle.sh`, SSH/rsync, local operator records under `record/` and `local-run-records/`

---

### Task 1: Record The Approved Design And Freeze Run Rules

**Files:**
- Create: `docs/plans/2026-04-15-5b-append-8x4-materialize-design.md`
- Create: `docs/plans/2026-04-15-5b-append-8x4-materialize.md`
- Update later: `record/`

**Step 1: Freeze the execution rules**

Record:

- `8` workers
- `8c16g` each
- `4` shards per host
- `shard-count=32`
- main append round plus optional top-up round
- final `materialize` on the last append `run_id`

**Step 2: Freeze the shard mapping**

Record:

- host 1: `0,8,16,24`
- host 2: `1,9,17,25`
- host 3: `2,10,18,26`
- host 4: `3,11,19,27`
- host 5: `4,12,20,28`
- host 6: `5,13,21,29`
- host 7: `6,14,22,30`
- host 8: `7,15,23,31`

**Step 3: Freeze success criteria**

Record:

- total rows `>= 5,000,000,000`
- no `bootstrap`
- no `price_history` rerun
- no append-ledger `indeterminate` leftovers
- final `materialize` completed

### Task 2: Capture A Fresh Database Baseline

**Files:**
- Reference: `audit-db.ts`
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Record current table counts**

Run the audit queries or `audit-db.ts` equivalent to capture:

- total row count across main tables
- `swap_transactions`
- `price_history`
- major derived tables

**Step 2: Record current checkpoint tables**

Query:

- `prepare_runs`
- `prepare_shard_progress`
- `prepare_append_shard_leases`
- `prepare_append_swap_batches`
- `prepare_materialize_checkpoints`

**Step 3: Save baseline evidence**

Write the SQL commands, outputs, timestamps, and the computed gap to `5B` under
`record/<timestamp>/`.

### Task 3: Validate Recovery Paths Before Launch

**Files:**
- Reference: `sysbench_dex_loadgen/lib/shard_prepare.lua`
- Reference: `sysbench_dex_loadgen/lib/prepare_state.lua`
- Reference: `sysbench_dex_loadgen/lib/materialize.lua`
- Test: `sysbench_dex_loadgen/tests/test_prepare_state_schema.sh`
- Test: `sysbench_dex_loadgen/tests/test_swap_seed_append_batch_insert.sh`
- Test: `sysbench_dex_loadgen/tests/test_shard_prepare_append_reconcile.sh`
- Test: `sysbench_dex_loadgen/tests/test_shard_prepare_retry_reduces_batch_size.sh`
- Test: `sysbench_dex_loadgen/tests/test_materialize_new_run_rebuilds_live_tables.sh`
- Test: `sysbench_dex_loadgen/tests/test_materialize_retry_2013.sh`

**Step 1: Run append-ledger tests**

Run:

```bash
bash sysbench_dex_loadgen/tests/test_prepare_state_schema.sh
bash sysbench_dex_loadgen/tests/test_swap_seed_append_batch_insert.sh
bash sysbench_dex_loadgen/tests/test_shard_prepare_append_reconcile.sh
bash sysbench_dex_loadgen/tests/test_shard_prepare_retry_reduces_batch_size.sh
```

Expected: all pass.

**Step 2: Run materialize recovery tests**

Run:

```bash
bash sysbench_dex_loadgen/tests/test_materialize_new_run_rebuilds_live_tables.sh
bash sysbench_dex_loadgen/tests/test_materialize_retry_2013.sh
```

Expected: all pass.

**Step 3: Stop execution if tests fail**

Do not provision or launch workers until the recovery tests are green.

### Task 4: Compute The Main-Round Gap And Target

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Compute the exact gap to 5B**

Use the fresh table counts to calculate:

- current total rows
- target rows
- exact missing rows

**Step 2: Convert the gap into `swap_count`**

Use the table-count delta as the main-round append target. Record both:

- the full gap
- the chosen main-round `swap_count`

**Step 3: Generate a fresh main-round run-id**

Create a new append `run_id` dedicated to the main round and record it before
launch.

### Task 5: Prepare AWS Worker Provisioning

**Files:**
- Reference: `record/restart-32shard-20260410-095156/commands/launch-shard-11.cmd.sh`
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Reuse the known-good EC2 shape**

Prepare `aws ec2 run-instances` commands for:

- region `ap-southeast-1`
- instance type `c6i.2xlarge`
- `8` instances
- worker tags identifying the round and host role

**Step 2: Record the provisioning parameters**

Record:

- AMI
- subnet and security group
- key pair
- tags

**Step 3: Save provisioning commands**

Store the exact launch and wait commands in `record/<timestamp>/commands/`.

### Task 6: Provision The 8 Workers And Record Inventory

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Launch the 8 EC2 instances**

Run the prepared `aws ec2 run-instances` commands.

**Step 2: Wait for readiness**

Run `aws ec2 wait instance-running`, then verify each host with SSH.

**Step 3: Record the final inventory**

Save:

- instance ID
- public IP
- private IP
- AZ
- assigned shard list

### Task 7: Sync Code And Verify Worker Dependencies

**Files:**
- Reference: `sysbench_dex_loadgen/tools/run_shard_bundle.sh`
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Rsync the workload tree**

Sync the current `sysbench_dex_loadgen/` tree to every host.

**Step 2: Verify runtime tools**

Check on each host:

- `sysbench`
- `mysql`
- `rsync`
- target directories under `~/chainscope_workload`

**Step 3: Verify bundle launcher**

Check that `~/chainscope_workload/sysbench_dex_loadgen/tools/run_shard_bundle.sh`
is present and executable on every worker.

### Task 8: Run A 1-Host Canary

**Files:**
- Reference: `sysbench_dex_loadgen/tools/run_shard_bundle.sh`
- Update later: `record/`

**Step 1: Generate the canary command**

Launch one host with its `4` assigned shards using:

- `phase=shard-prepare`
- `resume-from=swaps`
- the main-round `run_id`
- `shard-count=32`
- main-round `swap_count`

**Step 2: Watch the canary for 10-15 minutes**

Check:

- remote logs
- shard processes
- `prepare_append_swap_batches`
- shard progress rows

**Step 3: Promote or stop**

If the canary shows no `indeterminate` state and no pathological retry loop,
proceed to full rollout. Otherwise stop and fix the issue first.

### Task 9: Launch The Full Main Append Round

**Files:**
- Reference: `sysbench_dex_loadgen/tools/run_shard_bundle.sh`
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Start the remaining 7 hosts**

Launch all remaining shard groups with the same main-round `run_id`.

**Step 2: Record remote launch commands**

Save the exact `ssh`, `rsync`, and start commands under `record/<timestamp>/`.

**Step 3: Verify all 32 shard workers are present**

Confirm every shard ID `0..31` has one active worker or one clean completion
path.

### Task 10: Monitor, Recover, And Finish The Main Round

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Monitor progress repeatedly**

Capture:

- shard process liveness
- shard log tails
- shard completion rows
- append-ledger status
- estimated completion time

**Step 2: Recover only failed shards**

If one shard fails:

- inspect its log
- rerun only that shard
- keep the same main-round `run_id`
- use `--resume-from=swaps` when needed

**Step 3: Block on `indeterminate`**

If any append-ledger row becomes `indeterminate`, stop and resolve it before
continuing.

### Task 11: Recount Tables And Decide On Top-Up

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Recount the dataset after the main round**

Record:

- total rows
- `swap_transactions`
- `price_history`

**Step 2: Decide whether top-up is needed**

If total rows are already `>= 5B`, skip the top-up round.

If total rows are still `< 5B`, compute the exact remaining gap.

**Step 3: Record the decision**

Save the recount SQL outputs and a short decision note under `record/`.

### Task 12: Run The Optional Top-Up Round

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Generate a fresh top-up run-id**

Create a new append `run_id` only if the recount still shows a gap.

**Step 2: Launch the top-up round across all 32 shards**

Reuse the same `8` hosts and mapping, but set `swap_count` only to the
remaining gap.

**Step 3: Recount again**

Verify the total row count is now at least `5B`.

### Task 13: Drain Non-Materialize Hosts

**Files:**
- Update later: `record/`

**Step 1: Choose one remaining host for materialize**

Keep one host with known-good connectivity and current code.

**Step 2: Stop or release the other 7 hosts**

Record the `aws ec2 stop-instances` or termination command set.

**Step 3: Verify only the selected host remains**

Record the final host inventory before materialize starts.

### Task 14: Run Materialize On The Final Append Run-Id

**Files:**
- Reference: `sysbench_dex_loadgen/prepare_full.lua`
- Reference: `sysbench_dex_loadgen/lib/materialize.lua`
- Update later: `record/`

**Step 1: Select the materialize run-id**

Use:

- the main-round `run_id` if the main round already reached `5B`
- otherwise the top-up `run_id`

**Step 2: Launch materialize on the selected host**

Run `phase=materialize` with the final append `run_id`.

**Step 3: Resume safely on failure**

If materialize fails, rerun it against the same `run_id` and use the existing
checkpoint path rather than clearing derived tables.

### Task 15: Audit Final State And Close The Round

**Files:**
- Update later: `record/`
- Update later: `local-run-records/`

**Step 1: Verify final table counts**

Record:

- total rows
- `swap_transactions`
- live tables
- vector and auxiliary tables

**Step 2: Verify checkpoint completion**

Check:

- `prepare_shard_progress`
- `prepare_materialize_checkpoints`
- append-ledger leftovers

**Step 3: Write the operator summary**

Store:

- final counts
- total duration
- failures and recoveries
- retained host and stopped hosts
- remaining risks, if any
