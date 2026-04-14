local M = {}

local RNG = {}
RNG.__index = RNG

function RNG:uniform()
  self.state = (1103515245 * self.state + 12345) % 2147483648
  return self.state / 2147483648
end

function RNG:integer(min_value, max_value)
  return min_value + math.floor(self:uniform() * ((max_value - min_value) + 1))
end

function M.new(seed)
  local state = tonumber(seed) or 0
  if state <= 0 then
    state = os.time()
  end

  return setmetatable({state = state % 2147483648}, RNG)
end

function M.build_weighted_picker(items, weight_fn)
  local cumulative = {}
  local total = 0

  for index, item in ipairs(items) do
    local weight = math.max(0.0001, tonumber(weight_fn(item, index)) or 0.0001)
    total = total + weight
    cumulative[index] = total
  end

  if #items == 0 then
    return function()
      return nil, nil
    end
  end

  return function(rng)
    local target = rng:uniform() * total
    local index = M.find_weighted_index(cumulative, target, total)
    return items[index], index
  end
end

function M.find_weighted_index(cumulative, target, total)
  local upper = #cumulative
  if upper == 0 then
    return nil
  end

  local effective_total = tonumber(total) or cumulative[upper] or 0
  if effective_total <= 0 then
    return upper
  end

  local goal = tonumber(target) or 0
  if goal <= 0 then
    return 1
  end
  if goal >= effective_total then
    return upper
  end

  local lower = 1
  while lower < upper do
    local middle = math.floor((lower + upper) / 2)
    if goal <= cumulative[middle] then
      upper = middle
    else
      lower = middle + 1
    end
  end

  return lower
end

return M
