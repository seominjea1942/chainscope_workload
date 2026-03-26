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

  return function(rng)
    local target = rng:uniform() * total
    for index, upper_bound in ipairs(cumulative) do
      if target <= upper_bound then
        return items[index], index
      end
    end

    return items[#items], #items
  end
end

return M
