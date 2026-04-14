local M = {}

local function safe_tostring(value)
  local ok, rendered = pcall(function()
    return tostring(value)
  end)
  if ok and rendered and rendered ~= "" then
    return rendered
  end
  return nil
end

local function key_sorter(left, right)
  return tostring(left) < tostring(right)
end

local function render_value(value, seen, depth)
  local value_type = type(value)
  if value_type == "string" or value_type == "number" or value_type == "boolean" then
    return tostring(value)
  end

  if value_type ~= "table" then
    return safe_tostring(value) or string.format("<%s>", value_type)
  end

  if seen[value] then
    return "<cycle>"
  end
  seen[value] = true

  if depth >= 4 then
    return "<max-depth>"
  end

  local keys = {}
  for key, _ in pairs(value) do
    keys[#keys + 1] = key
  end
  table.sort(keys, key_sorter)

  local parts = {}
  for _, key in ipairs(keys) do
    parts[#parts + 1] = string.format(
      "%s=%s",
      tostring(key),
      render_value(value[key], seen, depth + 1)
    )
  end

  local rendered = safe_tostring(value)
  if rendered and rendered ~= "" and not string.match(rendered, "^table:%s") then
    return string.format("%s {%s}", rendered, table.concat(parts, ", "))
  end

  return string.format("{%s}", table.concat(parts, ", "))
end

function M.render(err, label)
  if type(err) == "string" then
    return err
  end

  local detail = render_value(err, {}, 0)
  if detail and detail ~= "" then
    return string.format("non-string %s (%s): %s", label or "runtime error", type(err), detail)
  end

  return string.format("unrenderable %s (%s)", label or "runtime error", type(err))
end

return M
