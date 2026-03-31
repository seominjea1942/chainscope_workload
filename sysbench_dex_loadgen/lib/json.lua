local M = {
  null = {},
}

local function decode_error(message, position)
  error(string.format("invalid JSON at byte %d: %s", position, message))
end

local function decode(text)
  local length = #text
  local position = 1

  local function peek()
    return text:sub(position, position)
  end

  local function consume(expected)
    if text:sub(position, position + #expected - 1) ~= expected then
      decode_error("expected " .. expected, position)
    end
    position = position + #expected
  end

  local function skip_whitespace()
    while true do
      local byte = text:byte(position)
      if byte ~= 32 and byte ~= 9 and byte ~= 10 and byte ~= 13 then
        break
      end
      position = position + 1
    end
  end

  local parse_value

  local function parse_string()
    if peek() ~= "\"" then
      decode_error("expected string", position)
    end

    position = position + 1
    local out = {}
    while position <= length do
      local char = text:sub(position, position)
      if char == "\"" then
        position = position + 1
        return table.concat(out)
      end

      if char == "\\" then
        local escape = text:sub(position + 1, position + 1)
        if escape == "\"" or escape == "\\" or escape == "/" then
          out[#out + 1] = escape
          position = position + 2
        elseif escape == "b" then
          out[#out + 1] = "\b"
          position = position + 2
        elseif escape == "f" then
          out[#out + 1] = "\f"
          position = position + 2
        elseif escape == "n" then
          out[#out + 1] = "\n"
          position = position + 2
        elseif escape == "r" then
          out[#out + 1] = "\r"
          position = position + 2
        elseif escape == "t" then
          out[#out + 1] = "\t"
          position = position + 2
        elseif escape == "u" then
          local hex = text:sub(position + 2, position + 5)
          if not hex:match("^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
            decode_error("invalid unicode escape", position)
          end
          local codepoint = tonumber(hex, 16)
          if codepoint <= 0x7F then
            out[#out + 1] = string.char(codepoint)
          elseif codepoint <= 0x7FF then
            out[#out + 1] = string.char(
              0xC0 + math.floor(codepoint / 0x40),
              0x80 + (codepoint % 0x40)
            )
          else
            out[#out + 1] = string.char(
              0xE0 + math.floor(codepoint / 0x1000),
              0x80 + (math.floor(codepoint / 0x40) % 0x40),
              0x80 + (codepoint % 0x40)
            )
          end
          position = position + 6
        else
          decode_error("invalid escape sequence", position)
        end
      else
        out[#out + 1] = char
        position = position + 1
      end
    end

    decode_error("unterminated string", position)
  end

  local function parse_number()
    local start = position
    local char = peek()
    if char == "-" then
      position = position + 1
    end

    char = peek()
    if char == "0" then
      position = position + 1
    elseif char:match("%d") then
      repeat
        position = position + 1
        char = peek()
      until not char:match("%d")
    else
      decode_error("invalid number", position)
    end

    if peek() == "." then
      position = position + 1
      if not peek():match("%d") then
        decode_error("invalid number", position)
      end
      repeat
        position = position + 1
      until not peek():match("%d")
    end

    char = peek()
    if char == "e" or char == "E" then
      position = position + 1
      char = peek()
      if char == "+" or char == "-" then
        position = position + 1
      end
      if not peek():match("%d") then
        decode_error("invalid number", position)
      end
      repeat
        position = position + 1
      until not peek():match("%d")
    end

    local value = tonumber(text:sub(start, position - 1))
    if value == nil then
      decode_error("invalid number", start)
    end
    return value
  end

  local function parse_array()
    local out = {}
    consume("[")
    skip_whitespace()
    if peek() == "]" then
      position = position + 1
      return out
    end

    while true do
      out[#out + 1] = parse_value()
      skip_whitespace()
      local char = peek()
      if char == "]" then
        position = position + 1
        return out
      end
      if char ~= "," then
        decode_error("expected ',' or ']'", position)
      end
      position = position + 1
      skip_whitespace()
    end
  end

  local function parse_object()
    local out = {}
    consume("{")
    skip_whitespace()
    if peek() == "}" then
      position = position + 1
      return out
    end

    while true do
      if peek() ~= "\"" then
        decode_error("expected string key", position)
      end
      local key = parse_string()
      skip_whitespace()
      consume(":")
      skip_whitespace()
      out[key] = parse_value()
      skip_whitespace()
      local char = peek()
      if char == "}" then
        position = position + 1
        return out
      end
      if char ~= "," then
        decode_error("expected ',' or '}'", position)
      end
      position = position + 1
      skip_whitespace()
    end
  end

  function parse_value()
    skip_whitespace()
    local char = peek()
    if char == "\"" then
      return parse_string()
    end
    if char == "{" then
      return parse_object()
    end
    if char == "[" then
      return parse_array()
    end
    if char == "-" or char:match("%d") then
      return parse_number()
    end
    if text:sub(position, position + 3) == "true" then
      position = position + 4
      return true
    end
    if text:sub(position, position + 4) == "false" then
      position = position + 5
      return false
    end
    if text:sub(position, position + 3) == "null" then
      position = position + 4
      return M.null
    end
    decode_error("unexpected token", position)
  end

  local value = parse_value()
  skip_whitespace()
  if position <= length then
    decode_error("unexpected trailing characters", position)
  end

  return value
end

function M.decode(text)
  assert(type(text) == "string", "json.decode expects a string")
  return decode(text)
end

return M
