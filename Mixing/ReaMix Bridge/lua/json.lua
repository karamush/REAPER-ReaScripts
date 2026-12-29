-- @noindex
-- Minimal, dependency-free JSON encoder/decoder for Lua 5.1+.
-- Used by the REAPER-side bridge (REAPER 7 embeds Lua 5.4).
-- Based on the public-domain-style rxi/json.lua design, trimmed and adapted.

local json = {}

local NULL = setmetatable({}, { __tostring = function() return "null" end })
json.null = NULL

local object_mt = { __jsontype = "object" }

--- Mark a table as a JSON object ({} instead of [] when empty).
function json.object(t)
  return setmetatable(t or {}, object_mt)
end

local function is_object(t)
  local mt = getmetatable(t)
  return mt ~= nil and mt.__jsontype == "object"
end

local function is_nonfinite(v)
  return v ~= v or v == math.huge or v == -math.huge
end

--------------------------------------------------------------------------------
-- Encoding
--------------------------------------------------------------------------------

local escapes = {
  [34] = '\\"',
  [92] = "\\\\",
  [8] = "\\b",
  [12] = "\\f",
  [10] = "\\n",
  [13] = "\\r",
  [9] = "\\t",
}

local function encode_string(s)
  local out = { '"' }
  local n = #s
  local start = 1
  for i = 1, n do
    local b = s:byte(i)
    local esc = escapes[b]
    if esc then
      if i > start then out[#out + 1] = s:sub(start, i - 1) end
      out[#out + 1] = esc
      start = i + 1
    elseif b < 32 then
      if i > start then out[#out + 1] = s:sub(start, i - 1) end
      out[#out + 1] = string.format("\\u%04x", b)
      start = i + 1
    end
  end
  if start <= n then out[#out + 1] = s:sub(start) end
  out[#out + 1] = '"'
  return table.concat(out)
end

local function encode_number(v)
  if is_nonfinite(v) then return "null" end
  if v == math.floor(v) and math.abs(v) < 1e15 then
    return string.format("%d", v)
  end
  return string.format("%.15g", v)
end

local encode_value

local function table_is_array(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
      return false
    end
    n = n + 1
  end
  for i = 1, n do
    if t[i] == nil then return false end
  end
  return true, n
end

encode_value = function(v, out, seen, depth)
  if depth > 128 then error("json: maximum nesting depth exceeded") end
  local tv = type(v)
  if v == nil then
    out[#out + 1] = "null"
  elseif v == NULL then
    out[#out + 1] = "null"
  elseif tv == "boolean" then
    out[#out + 1] = v and "true" or "false"
  elseif tv == "number" then
    out[#out + 1] = encode_number(v)
  elseif tv == "string" then
    out[#out + 1] = encode_string(v)
  elseif tv == "table" then
    if seen[v] then error("json: circular reference") end
    seen[v] = true
    if is_object(v) then
      out[#out + 1] = "{"
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      for i = 1, #keys do
        local k = keys[i]
        if i > 1 then out[#out + 1] = "," end
        out[#out + 1] = encode_string(tostring(k))
        out[#out + 1] = ":"
        encode_value(v[k], out, seen, depth + 1)
      end
      out[#out + 1] = "}"
    else
      local is_arr, n = table_is_array(v)
      if is_arr then
        out[#out + 1] = "["
        for i = 1, n do
          if i > 1 then out[#out + 1] = "," end
          encode_value(v[i], out, seen, depth + 1)
        end
        out[#out + 1] = "]"
      else
        out[#out + 1] = "{"
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = tostring(k) end
        table.sort(keys)
        -- Re-read by original keys; numeric/string keys with same tostring are not expected.
        local map = {}
        for k in pairs(v) do map[tostring(k)] = v[k] end
        for i = 1, #keys do
          if i > 1 then out[#out + 1] = "," end
          out[#out + 1] = encode_string(keys[i])
          out[#out + 1] = ":"
          encode_value(map[keys[i]], out, seen, depth + 1)
        end
        out[#out + 1] = "}"
      end
    end
    seen[v] = nil
  else
    error("json: unsupported type " .. tv)
  end
end

function json.encode(v)
  local out = {}
  encode_value(v, out, {}, 0)
  return table.concat(out)
end

--------------------------------------------------------------------------------
-- Decoding
--------------------------------------------------------------------------------

local function codepoint_to_utf8(cp)
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + (cp % 0x40))
  elseif cp < 0x10000 then
    return string.char(
      0xE0 + math.floor(cp / 0x1000),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  elseif cp <= 0x10FFFF then
    return string.char(
      0xF0 + math.floor(cp / 0x40000),
      0x80 + (math.floor(cp / 0x1000) % 0x40),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  end
  error("json: invalid unicode codepoint")
end

local function decode_error(s, i, msg)
  local line, col = 1, 1
  for j = 1, math.min(i - 1, #s) do
    if s:byte(j) == 10 then line = line + 1; col = 1 else col = col + 1 end
  end
  error(string.format("json: %s at line %d col %d", msg, line, col), 0)
end

local function skip_ws(s, i)
  local _, e = s:find("^[ \t\r\n]*", i)
  return (e or i - 1) + 1
end

local parse_value

local function parse_string(s, i)
  -- s:byte(i) == 34 (opening quote)
  i = i + 1
  local out = {}
  local n = #s
  while true do
    if i > n then decode_error(s, i, "unterminated string") end
    local b = s:byte(i)
    if b == 34 then
      return table.concat(out), i + 1
    elseif b == 92 then
      local e = s:sub(i + 1, i + 1)
      if e == '"' or e == "\\" or e == "/" then
        out[#out + 1] = e
        i = i + 2
      elseif e == "b" then out[#out + 1] = "\b"; i = i + 2
      elseif e == "f" then out[#out + 1] = "\f"; i = i + 2
      elseif e == "n" then out[#out + 1] = "\n"; i = i + 2
      elseif e == "r" then out[#out + 1] = "\r"; i = i + 2
      elseif e == "t" then out[#out + 1] = "\t"; i = i + 2
      elseif e == "u" then
        local hex = s:sub(i + 2, i + 5)
        if not hex:match("^%x%x%x%x$") then decode_error(s, i, "invalid unicode escape") end
        local cp = tonumber(hex, 16)
        i = i + 6
        if cp >= 0xD800 and cp <= 0xDBFF then
          -- high surrogate: must be followed by a low surrogate
          if s:sub(i, i + 1) ~= "\\u" then decode_error(s, i, "missing low surrogate") end
          local hex2 = s:sub(i + 2, i + 5)
          if not hex2:match("^%x%x%x%x$") then decode_error(s, i, "invalid unicode escape") end
          local lo = tonumber(hex2, 16)
          if lo < 0xDC00 or lo > 0xDFFF then decode_error(s, i, "invalid low surrogate") end
          cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
          i = i + 6
        elseif cp >= 0xDC00 and cp <= 0xDFFF then
          decode_error(s, i - 6, "unexpected low surrogate")
        end
        out[#out + 1] = codepoint_to_utf8(cp)
      else
        decode_error(s, i, "invalid escape sequence")
      end
    elseif b < 32 then
      decode_error(s, i, "unescaped control character in string")
    else
      local j = i + 1
      while j <= n do
        local c = s:byte(j)
        if c == 34 or c == 92 or c < 32 then break end
        j = j + 1
      end
      out[#out + 1] = s:sub(i, j - 1)
      i = j
    end
  end
end

local function parse_number(s, i)
  local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
  if not num or num == "" or num == "-" then decode_error(s, i, "invalid number") end
  -- Reject malformed forms like "1e" (the pattern would match "1e" with empty exponent)
  if num:match("[eE][+-]?$") or num:match("%.$") then
    decode_error(s, i, "invalid number")
  end
  local v = tonumber(num)
  if not v then decode_error(s, i, "invalid number") end
  return v, i + #num
end

local function parse_array(s, i, depth)
  i = i + 1 -- skip [
  local arr = {}
  i = skip_ws(s, i)
  if s:sub(i, i) == "]" then return arr, i + 1 end
  local idx = 0
  while true do
    local v
    v, i = parse_value(s, i, depth + 1)
    idx = idx + 1
    arr[idx] = v
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == "]" then return arr, i + 1 end
    if c ~= "," then decode_error(s, i, "expected ',' or ']'") end
    i = skip_ws(s, i + 1)
  end
end

local function parse_object(s, i, depth)
  i = i + 1 -- skip {
  local obj = {}
  i = skip_ws(s, i)
  if s:sub(i, i) == "}" then return json.object(obj), i + 1 end
  while true do
    if s:sub(i, i) ~= '"' then decode_error(s, i, "expected string key") end
    local key
    key, i = parse_string(s, i)
    i = skip_ws(s, i)
    if s:sub(i, i) ~= ":" then decode_error(s, i, "expected ':'") end
    i = skip_ws(s, i + 1)
    local v
    v, i = parse_value(s, i, depth + 1)
    obj[key] = v
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == "}" then return json.object(obj), i + 1 end
    if c ~= "," then decode_error(s, i, "expected ',' or '}'") end
    i = skip_ws(s, i + 1)
  end
end

parse_value = function(s, i, depth)
  if depth > 128 then decode_error(s, i, "maximum nesting depth exceeded") end
  i = skip_ws(s, i)
  local c = s:sub(i, i)
  if c == "" then decode_error(s, i, "unexpected end of input") end
  if c == '"' then return parse_string(s, i) end
  if c == "{" then return parse_object(s, i, depth) end
  if c == "[" then return parse_array(s, i, depth) end
  if c == "-" or (c >= "0" and c <= "9") then return parse_number(s, i) end
  if s:sub(i, i + 3) == "true" then return true, i + 4 end
  if s:sub(i, i + 4) == "false" then return false, i + 5 end
  if s:sub(i, i + 3) == "null" then return NULL, i + 4 end
  decode_error(s, i, "unexpected character '" .. c .. "'")
end

function json.decode(s)
  if type(s) ~= "string" then error("json.decode expects a string", 2) end
  -- Strip an optional UTF-8 BOM.
  if s:sub(1, 3) == "\239\187\191" then s = s:sub(4) end
  local v, i = parse_value(s, 1, 0)
  i = skip_ws(s, i)
  if i <= #s then decode_error(s, i, "trailing characters") end
  return v
end

return json
