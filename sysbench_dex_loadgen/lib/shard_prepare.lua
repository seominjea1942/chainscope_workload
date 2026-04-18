local error_render = require("error_render")

local M = {}

local function shallow_copy(tbl)
  local out = {}
  for key, value in pairs(tbl or {}) do
    out[key] = value
  end
  return out
end

local function render_runtime_error(err)
  return error_render.render(err, "runtime error")
end

local function runtime_error_handler(err)
  return debug.traceback(render_runtime_error(err), 2)
end

local function is_retryable_swap_error(err)
  local message = render_runtime_error(err)
  if string.find(message, "2013", 1, true) ~= nil and
      string.find(message, "Lost connection to MySQL server during query", 1, true) ~= nil then
    return true
  end

  if string.find(message, "9004", 1, true) ~= nil and
      string.find(message, "Resolve lock timeout", 1, true) ~= nil then
    return true
  end

  return string.find(message, "1105", 1, true) ~= nil and
    string.find(string.lower(message), "lock wait timeout", 1, true) ~= nil
end

local function initial_append_batch_size(cfg)
  local configured = math.max(1, tonumber((cfg or {}).insert_batch_size) or 1)
  return math.max(1, math.min(configured, tonumber((cfg or {}).swap_append_initial_batch_size) or 10000))
end

local function minimum_append_batch_size(cfg)
  local configured = tonumber((cfg or {}).swap_append_min_batch_size) or 1000
  return math.max(1, math.min(initial_append_batch_size(cfg), configured))
end

local function next_retry_insert_batch_size(current_size, minimum_size)
  local current = math.max(1, tonumber(current_size) or 1)
  local minimum = math.max(1, tonumber(minimum_size) or 1)

  if current <= minimum then
    return current
  end

  if current > 5000 then
    return math.max(5000, math.floor(current / 2))
  end

  if current > 2500 then
    return 2500
  end

  return minimum
end

local function mark_failed_best_effort(con, cfg, deps, original_error)
  if deps.mark_failed then
    deps.mark_failed(cfg, original_error)
    return
  end

  deps.prepare_state.mark_shard(con, cfg, "failed")
end

local function expected_swaps_for_shard(cfg)
  if cfg.phase ~= "shard-prepare" then
    return math.max(0, tonumber(cfg.swap_count) or 0)
  end

  local shard_count = math.max(1, tonumber(cfg.shard_count) or 1)
  local swap_count = math.max(0, tonumber(cfg.swap_count) or 0)
  local base = math.floor(swap_count / shard_count)
  local remainder = swap_count % shard_count
  local shard_id = tonumber(cfg.shard_id) or 0
  if shard_id < remainder then
    return base + 1
  end
  return base
end

local function initial_swap_rng_state(cfg)
  return (tonumber(cfg.seed) or 0) + ((tonumber(cfg.shard_id) or 0) * 104729)
end

local function build_batch_cfg(cfg, batch)
  local batch_cfg = shallow_copy(cfg)
  batch_cfg._swap_resume_index = math.max(1, tonumber((batch or {}).batch_start_seq) or 1)
  batch_cfg._swap_end_index = math.max(batch_cfg._swap_resume_index, tonumber((batch or {}).batch_end_seq) or batch_cfg._swap_resume_index)
  batch_cfg._swap_resume_rng_state = tonumber((batch or {}).start_rng_state) or 0
  batch_cfg.insert_batch_size = math.max(1, batch_cfg._swap_end_index - batch_cfg._swap_resume_index + 1)
  return batch_cfg
end

local function build_lease_options(cfg)
  local shard_id = tonumber(cfg.shard_id) or 0
  local nonce = string.format("%d-%d", os.time(), math.floor(os.clock() * 1000000))
  return {
    owner_id = string.format("%s:%d:%s", tostring(cfg.run_id or "run"), shard_id, nonce),
    lease_token = string.format("lease:%s:%d", nonce, shard_id),
    lease_ttl_sec = math.max(30, tonumber((cfg or {}).swap_append_lease_ttl_sec) or 300),
  }
end

local function reconnect_for_swaps(active_con, cfg, deps, current_error)
  if not deps.reconnect then
    return nil
  end

  local reconnect_ok, retry_con = pcall(deps.reconnect, active_con, cfg, current_error)
  if reconnect_ok then
    return retry_con
  end

  return nil
end

local function reconcile_inflight_batch(active_con, cfg, deps, pools, lease, batch)
  local plan_cfg = build_batch_cfg(cfg, batch)
  local plan = deps.history.plan_swap_batch(pools, plan_cfg)
  if (tonumber(plan.count) or 0) == 0 then
    deps.prepare_state.mark_append_swap_batch_committed(active_con, cfg, lease, batch, "reconciled", plan.next_rng_state)
    return "reconciled"
  end

  local existing = tonumber(deps.history.count_existing_swap_signatures(active_con, plan.signatures)) or 0
  if existing == (tonumber(plan.count) or 0) then
    deps.prepare_state.mark_append_swap_batch_committed(active_con, cfg, lease, batch, "reconciled", plan.next_rng_state)
    return "reconciled"
  end

  if existing == 0 then
    return "replay"
  end

  local message = string.format(
    "append swap batch indeterminate for run-id=%s shard=%d start=%d end=%d existing=%d expected=%d",
    tostring(cfg.run_id),
    tonumber(cfg.shard_id) or 0,
    tonumber(batch.batch_start_seq) or 0,
    tonumber(batch.batch_end_seq) or 0,
    existing,
    tonumber(plan.count) or 0
  )
  deps.prepare_state.mark_append_swap_batch_indeterminate(active_con, cfg, lease, batch, message)
  error(message)
end

local function run_swap_stage(con, cfg, deps, pools)
  assert(deps.prepare_state.acquire_append_shard_lease, "prepare_state.acquire_append_shard_lease is required")
  assert(deps.prepare_state.load_inflight_append_swap_batch, "prepare_state.load_inflight_append_swap_batch is required")
  assert(deps.prepare_state.claim_next_append_swap_batch, "prepare_state.claim_next_append_swap_batch is required")
  assert(deps.prepare_state.mark_append_swap_batch_committed, "prepare_state.mark_append_swap_batch_committed is required")
  assert(deps.prepare_state.mark_append_swap_batch_indeterminate, "prepare_state.mark_append_swap_batch_indeterminate is required")
  assert(deps.history.plan_swap_batch, "history.plan_swap_batch is required")
  assert(deps.history.count_existing_swap_signatures, "history.count_existing_swap_signatures is required")

  local target_swaps = expected_swaps_for_shard(cfg)
  if target_swaps <= 0 then
    return 0
  end

  local active_con = con
  local batch_size = initial_append_batch_size(cfg)
  local minimum_batch_size = minimum_append_batch_size(cfg)
  local lease_options = build_lease_options(cfg)
  local lease = deps.prepare_state.acquire_append_shard_lease(active_con, cfg, lease_options)
  local inserted_total = 0

  local function renew_lease()
    if deps.prepare_state.renew_append_shard_lease then
      lease = deps.prepare_state.renew_append_shard_lease(active_con, cfg, lease, {
        lease_ttl_sec = lease_options.lease_ttl_sec,
      })
    end
  end

  local function reacquire_lease()
    lease = deps.prepare_state.acquire_append_shard_lease(active_con, cfg, lease_options)
  end

  local ok, result = xpcall(function()
    while true do
      renew_lease()

      local batch = deps.prepare_state.load_inflight_append_swap_batch(active_con, cfg)
      local is_inflight = batch ~= nil
      if not batch then
        batch = deps.prepare_state.claim_next_append_swap_batch(
          active_con,
          cfg,
          lease,
          target_swaps,
          batch_size,
          initial_swap_rng_state(cfg)
        )
      end

      if not batch then
        break
      end

      if is_inflight then
        local inflight_action = reconcile_inflight_batch(active_con, cfg, deps, pools, lease, batch)
        if inflight_action == "reconciled" then
          goto continue
        end
      end

      local swap_cfg = build_batch_cfg(cfg, batch)
      local write_ok, swap_count_or_error, next_rng_state = xpcall(function()
        return deps.history.seed_swaps(active_con, pools, swap_cfg)
      end, runtime_error_handler)

      if write_ok then
        deps.prepare_state.mark_append_swap_batch_committed(active_con, cfg, lease, batch, "direct", next_rng_state)
        inserted_total = inserted_total + (tonumber(swap_count_or_error) or 0)
        goto continue
      end

      local rendered_error = render_runtime_error(swap_count_or_error)
      if not is_retryable_swap_error(rendered_error) then
        error(rendered_error)
      end

      local retry_con = reconnect_for_swaps(active_con, cfg, deps, rendered_error)
      if retry_con then
        active_con = retry_con
        reacquire_lease()
      end

      local retry_action = reconcile_inflight_batch(active_con, cfg, deps, pools, lease, batch)
      if retry_action == "reconciled" then
        goto continue
      end

      local current_batch_size = math.max(1, (tonumber(batch.batch_end_seq) or 0) - (tonumber(batch.batch_start_seq) or 1) + 1)
      local next_batch_size = next_retry_insert_batch_size(current_batch_size, minimum_batch_size)
      if next_batch_size >= current_batch_size then
        error(rendered_error)
      end

      batch_size = next_batch_size
      deps.prepare_state.shrink_append_swap_batch(
        active_con,
        cfg,
        lease,
        batch,
        (tonumber(batch.batch_start_seq) or 1) + next_batch_size - 1,
        rendered_error
      )

      io.stderr:write(string.format(
        "WARN: shrinking append swap batch for run-id=%s shard=%d to %d after retryable error: %s\n",
        tostring(cfg.run_id),
        tonumber(cfg.shard_id) or 0,
        next_batch_size,
        rendered_error
      ))

      ::continue::
    end

    return inserted_total
  end, runtime_error_handler)

  if deps.prepare_state.release_append_shard_lease then
    pcall(deps.prepare_state.release_append_shard_lease, active_con, cfg, lease)
  end

  if not ok then
    error(result)
  end

  return result
end

function M.run(con, cfg, deps)
  assert(deps and deps.prepare_state, "shard_prepare requires prepare_state dependency")
  assert(deps and deps.history, "shard_prepare requires history dependency")

  local resume_from = tostring((cfg or {}).resume_from or "")

  deps.prepare_state.ensure_run(con, cfg, {
    phase = cfg.phase,
    run_id = cfg.run_id,
    shard_count = cfg.shard_count,
    shard_id = cfg.shard_id,
    token_count = cfg.token_count,
    pool_count = cfg.pool_count,
    hot_pool_count = cfg.hot_pool_count,
    warm_pool_count = cfg.warm_pool_count,
  })
  deps.prepare_state.mark_shard(con, cfg, "running")

  local partial = {
    pool_count = 0,
    price_history_count = 0,
  }
  local ok, result = xpcall(function()
    local pools = deps.history.load_pools_for_prepare(con, cfg)
    partial.pool_count = #pools

    local price_history_count = 0
    if resume_from ~= "swaps" then
      price_history_count = deps.history.seed_price_history(con, pools, cfg)
      partial.price_history_count = price_history_count
    end

    local swap_count = run_swap_stage(con, cfg, deps, pools)

    deps.prepare_state.mark_shard(con, cfg, "completed")
    return {
      pool_count = #pools,
      price_history_count = price_history_count,
      swap_count = swap_count,
    }
  end, runtime_error_handler)

  if not ok then
    pcall(mark_failed_best_effort, con, cfg, deps, result)
    error(render_runtime_error(result))
  end

  return result
end

return M
