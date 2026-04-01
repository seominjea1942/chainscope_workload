local M = {}

function M.quote(value)
  local text = tostring(value)
  text = text:gsub("\\", "\\\\")
  text = text:gsub("'", "''")
  return "'" .. text .. "'"
end

function M.value(value)
  if value == nil then
    return "NULL"
  end
  if type(value) == "number" then
    return tostring(value)
  end
  if type(value) == "boolean" then
    return value and "1" or "0"
  end
  return M.quote(value)
end

function M.sorted_copy(rows, key)
  local out = {}
  for index, row in ipairs(rows or {}) do
    out[index] = row
  end
  table.sort(out, function(left, right)
    return tostring(left[key] or "") < tostring(right[key] or "")
  end)
  return out
end

return M
