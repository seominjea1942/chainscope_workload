#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local random = require("random")

local function linear_find(cumulative, target)
  for index, upper_bound in ipairs(cumulative) do
    if target <= upper_bound then
      return index
    end
  end
  return #cumulative
end

assert(type(random.find_weighted_index) == "function", "expected random.find_weighted_index to exist")

local cumulative = {0.5, 1.75, 3.25, 7.0, 9.5}
local total = cumulative[#cumulative]
local targets = {
  0.0,
  0.1,
  0.5,
  0.5000001,
  1.75,
  1.7500001,
  2.4,
  3.25,
  3.2500001,
  6.99,
  7.0,
  8.75,
  9.5,
}

for _, target in ipairs(targets) do
  local expected = linear_find(cumulative, target)
  local actual = random.find_weighted_index(cumulative, target, total)
  assert(expected == actual, string.format("target=%f expected=%d actual=%d", target, expected, actual))
end

local items = {"a", "b", "c", "d", "e"}
local weights = {0.5, 1.25, 1.5, 3.75, 2.5}
local picker = random.build_weighted_picker(items, function(_, index)
  return weights[index]
end)
local rng = {
  values = {0.00, 0.04, 0.18, 0.19, 0.34, 0.65, 0.94},
  idx = 0,
  uniform = function(self)
    self.idx = self.idx + 1
    return self.values[self.idx]
  end,
}

local cumulative_from_weights = {}
local running = 0
for _, weight in ipairs(weights) do
  running = running + weight
  cumulative_from_weights[#cumulative_from_weights + 1] = running
end

for _, expected_uniform in ipairs(rng.values) do
  local item, index = picker(rng)
  local target = expected_uniform * running
  local expected_index = linear_find(cumulative_from_weights, target)
  assert(index == expected_index, string.format("uniform=%f expected_index=%d actual_index=%d", expected_uniform, expected_index, index))
  assert(item == items[expected_index], string.format("uniform=%f wrong item", expected_uniform))
end

print("ok")
EOF
