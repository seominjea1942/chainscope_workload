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

local function next_retry_insert_batch_size(cfg)
  local current = math.max(1, tonumber((cfg or {}).insert_batch_size) or 1)
  if current <= 5000 then
    return current
  end

  return math.max(5000, math.floor(current / 2))
end

local function mark_failed_best_effort(con, cfg, deps, original_error)
  if deps.mark_failed then
    deps.mark_failed(cfg, original_error)
    return
  end

  deps.prepare_state.mark_shard(con, cfg, "failed")
end

local function resolve_swap_checkpoint(con, cfg, deps)
  if not deps.prepare_state or not deps.prepare_state.load_shard_checkpoint then
    return 1, 0
  end

  local checkpoint = deps.prepare_state.load_shard_checkpoint(con, cfg, "swaps")
  if not checkpoint then
    return 1, 0
  end

  return math.max(1, tonumber(checkpoint.next_swap_index) or 1), tonumber(checkpoint.rng_state) or 0
end

function M.run(con, cfg, deps)
  assert(deps and deps.prepare_state, "shard_prepare requires prepare_state dependency")
  assert(deps and deps.history, "shard_prepare requires history dependency")

  local resume_from = tostring((cfg or {}).resume_from or "")
  local retry_count = tonumber((cfg or {})._swap_resume_retry_count) or 0
  local retry_limit = tonumber((cfg or {}).swap_resume_retry_limit) or 3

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

  local stage = "load_pools"
  local partial = {
    pool_count = 0,
    price_history_count = 0,
  }
  local ok, result = xpcall(function()
    local pools = deps.history.load_pools_for_prepare(con, cfg)
    partial.pool_count = #pools
    local price_history_count = 0
    if resume_from ~= "swaps" then
      stage = "price_history"
      price_history_count = deps.history.seed_price_history(con, pools, cfg)
      partial.price_history_count = price_history_count
    end
    stage = "swaps"
    local swap_cfg = shallow_copy(cfg)
    local swap_resume_index, swap_resume_rng_state = resolve_swap_checkpoint(con, cfg, deps)
    swap_cfg._swap_resume_index = swap_resume_index
    swap_cfg._swap_resume_rng_state = swap_resume_rng_state
    if deps.prepare_state and deps.prepare_state.save_shard_checkpoint then
      swap_cfg._swap_checkpoint_callback = function(next_swap_index, rng_state)
        deps.prepare_state.save_shard_checkpoint(con, cfg, "swaps", next_swap_index, rng_state)
      end
    end
    local swap_count = deps.history.seed_swaps(con, pools, swap_cfg)

    deps.prepare_state.mark_shard(con, cfg, "completed")
    return {
      pool_count = #pools,
      price_history_count = price_history_count,
      swap_count = swap_count,
    }
  end, runtime_error_handler)

  if not ok then
    if stage == "swaps" and retry_count < retry_limit and deps.reconnect and is_retryable_swap_error(result) then
      local retry_cfg = shallow_copy(cfg)
      retry_cfg.resume_from = "swaps"
      retry_cfg._swap_resume_retry_count = retry_count + 1
      retry_cfg.insert_batch_size = next_retry_insert_batch_size(cfg)

      io.stderr:write(string.format(
        "WARN: retrying swap stage for run-id=%s shard=%d attempt=%d/%d with insert_batch_size=%d after error: %s\n",
        tostring(cfg.run_id),
        tonumber(cfg.shard_id) or 0,
        retry_cfg._swap_resume_retry_count,
        retry_limit,
        tonumber(retry_cfg.insert_batch_size) or 0,
        tostring(result)
      ))

      local reconnect_ok, retry_con = pcall(deps.reconnect, con, retry_cfg, result)
      if reconnect_ok and retry_con then
        local retry_result = M.run(retry_con, retry_cfg, deps)
        retry_result.pool_count = math.max(tonumber(retry_result.pool_count) or 0, partial.pool_count)
        retry_result.price_history_count = (tonumber(retry_result.price_history_count) or 0) + partial.price_history_count
        return retry_result
      end
    end

    pcall(mark_failed_best_effort, con, cfg, deps, result)
    error(render_runtime_error(result))
  end

  return result
end

return M
