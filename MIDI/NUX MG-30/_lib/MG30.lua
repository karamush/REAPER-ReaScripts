-- @noindex

local M = {}

M.SECTION = "NUX_MG30"
M.BPM_MIN = 40
M.BPM_MAX = 480
M.LOOP_CC_ACTION = 85
M.LOOP_CC_LEVEL = 84
M.LOOP_ACTIONS = {
  rec = 1, record = 1, play = 1, dub = 1,
  stop = 2,
  clear = 4,
  undo = 8, redo = 8,
}

function M.find_output()
  local count = reaper.GetNumMIDIOutputs()
  for i = 0, count - 1 do
    local ok, name = reaper.GetMIDIOutputName(i, "")
    if ok and name then
      local low = name:lower()
      if low:find("nux", 1, true) or low:find("mg-30", 1, true) or low:find("mg30", 1, true) then
        return i, name
      end
    end
  end
  return nil, nil
end

function M.send_preset(out, program, channel)
  program = math.floor(tonumber(program) or -1)
  if program < 0 or program > 127 then return false end
  channel = math.floor(tonumber(channel) or 1)
  if channel < 1 then channel = 1 elseif channel > 16 then channel = 16 end
  local status = 0xC0 + (channel - 1)
  reaper.SendMIDIMessageToHardware(out, string.char(status, program))
  return true
end

function M.send_cc(out, channel, controller, value)
  channel = math.floor(tonumber(channel) or 1)
  if channel < 1 then channel = 1 elseif channel > 16 then channel = 16 end
  controller = math.floor(tonumber(controller) or 0)
  if controller < 0 then controller = 0 elseif controller > 127 then controller = 127 end
  value = math.floor(tonumber(value) or 0)
  if value < 0 then value = 0 elseif value > 127 then value = 127 end
  reaper.SendMIDIMessageToHardware(out, string.char(0xB0 + (channel - 1), controller, value))
  return true
end

function M.loop_action_value(action)
  return M.LOOP_ACTIONS[tostring(action or ""):lower()]
end

function M.send_loop_action(out, action, channel)
  local value = M.loop_action_value(action)
  if not value then return false end
  return M.send_cc(out, channel or 1, M.LOOP_CC_ACTION, value)
end

function M.send_loop_level(out, level, channel)
  level = math.floor(tonumber(level) or -1)
  if level < 0 then level = 0 elseif level > 100 then level = 100 end
  M.send_cc(out, channel or 1, M.LOOP_CC_LEVEL, level)
  return level
end

function M.send_bpm(out, bpm)
  bpm = math.floor((tonumber(bpm) or M.BPM_MIN) + 0.5)
  if bpm < M.BPM_MIN then bpm = M.BPM_MIN end
  if bpm > M.BPM_MAX then bpm = M.BPM_MAX end
  local msg = string.char(
    0xF0, 0x43, 0x58, 0x70, 0x03, 0x01,
    math.floor(bpm / 128) % 128, bpm % 128,
    0x03, 0x00, 0x00, 0x00, 0x00, 0x00,
    0xF7
  )
  reaper.SendMIDIMessageToHardware(out, msg)
  return bpm
end

function M.parse_preset(value)
  local s = tostring(value or ""):match("^%s*(.-)%s*$")
  if s == "" then return nil end
  if s:match("^%d+$") then
    local n = tonumber(s)
    if n >= 0 and n <= 127 then return n end
    return nil
  end
  local bank, slot = s:match("^(%d+)%s*([A-Da-d])$")
  if not bank then return nil end
  bank = tonumber(bank)
  slot = slot:upper()
  local slot_index = ({ A = 0, B = 1, C = 2, D = 3 })[slot]
  if bank < 1 or bank > 32 or slot_index == nil then return nil end
  local program = (bank - 1) * 4 + slot_index
  if program < 0 or program > 127 then return nil end
  return program
end

function M.program_label(program)
  program = math.floor(tonumber(program) or 0)
  local bank = math.floor(program / 4) + 1
  local slot = ({ [0] = "A", [1] = "B", [2] = "C", [3] = "D" })[program % 4]
  return string.format("%02d%s", bank, slot)
end

function M.lower(text)
  text = tostring(text or "")
  if utf8 and utf8.codes and utf8.char then
    local ok, result = pcall(function()
      local out = {}
      for _, cp in utf8.codes(text) do
        if cp >= 0x410 and cp <= 0x42F then
          cp = cp + 0x20
        elseif cp == 0x401 then
          cp = 0x451
        elseif cp >= 0x41 and cp <= 0x5A then
          cp = cp + 0x20
        end
        out[#out + 1] = utf8.char(cp)
      end
      return table.concat(out)
    end)
    if ok then return result end
  end
  return text:lower()
end

-- Parses human-readable timeline directives from a marker name or item note:
--   "MG30: preset 07A, bpm 120"
--   "MG30: пресет 07A темп 120"
--   "MG30 07A"
-- Returns { program = 0..127, bpm = number } or nil.
function M.parse_directives(text)
  if not text or text == "" then return nil end
  local s = M.lower(text)
  local result = {}

  local token = s:match("пресет%s*[:=]?%s*([^%s,;]+)")
    or s:match("preset%s*[:=]?%s*([^%s,;]+)")
    or s:match("program%s*[:=]?%s*([^%s,;]+)")
    or s:match("программа%s*[:=]?%s*([^%s,;]+)")
  if not token then
    token = s:match("mg30%s*[:%-]?%s*(%d%d?%s*[a-d])%f[%W]")
  end
  if token then
    token = token:gsub("[%.,;:%)%]]+$", "")
    result.program = M.parse_preset(token)
  end

  local bpm = s:match("bpm%s*[:=]?%s*(%d+)")
    or s:match("tempo%s*[:=]?%s*(%d+)")
    or s:match("темп%s*[:=]?%s*(%d+)")
    or s:match("(%d+)%s*bpm")
  if bpm then result.bpm = tonumber(bpm) end

  if s:match("loop%s+rec%f[%W]") then
    result.loop_action = "rec"
  elseif s:match("loop%s+record%f[%W]") then
    result.loop_action = "rec"
  elseif s:match("loop%s+play%f[%W]") then
    result.loop_action = "play"
  elseif s:match("loop%s+dub%f[%W]") then
    result.loop_action = "dub"
  elseif s:match("loop%s+stop%f[%W]") then
    result.loop_action = "stop"
  elseif s:match("loop%s+clear%f[%W]") then
    result.loop_action = "clear"
  elseif s:match("loop%s+undo%f[%W]") then
    result.loop_action = "undo"
  elseif s:match("loop%s+redo%f[%W]") then
    result.loop_action = "redo"
  end

  local loop_level = s:match("loop%s+level%s*[:=]?%s*(%d+)")
    or s:match("loop%s+volume%s*[:=]?%s*(%d+)")
    or s:match("loop%s+громкость%s*[:=]?%s*(%d+)")
    or s:match("loop%s+уровень%s*[:=]?%s*(%d+)")
  if not loop_level and (s:find("loop", 1, true) or result.loop_action) then
    loop_level = s:match("level%s*[:=]?%s*(%d+)")
      or s:match("volume%s*[:=]?%s*(%d+)")
      or s:match("громкость%s*[:=]?%s*(%d+)")
      or s:match("уровень%s*[:=]?%s*(%d+)")
  end
  if loop_level then
    local v = math.floor(tonumber(loop_level) or 50)
    if v < 0 then v = 0 elseif v > 100 then v = 100 end
    result.loop_level = v
  end

  if result.program or result.bpm or result.loop_action or result.loop_level then return result end
  return nil
end

function M.request_current_program(out)
  reaper.SendMIDIMessageToHardware(out, string.char(0xF0, 0x43, 0x58, 0x70, 0x15, 0x00, 0xF7))
end

-- Returns program number from a MIDI input event:
--   Program Change (0xC0..0xCF) or SysEx reply to the 0x15 query.
function M.parse_program_update(buf)
  if not buf or #buf < 2 then return nil end
  local first = buf:byte(1)
  if first >= 0xC0 and first <= 0xCF then
    return buf:byte(2)
  end
  local offset = (first == 0xF0) and 1 or 0
  if #buf >= offset + 7
    and buf:byte(offset + 1) == 0x43
    and buf:byte(offset + 2) == 0x58
    and buf:byte(offset + 3) == 0x70
    and buf:byte(offset + 4) == 0x15
    and buf:byte(offset + 5) == 0x02 then
    return buf:byte(offset + 6)
  end
  return nil
end

function M.load_state()
  local state = {}
  local last = tonumber(reaper.GetExtState(M.SECTION, "last_program"))
  if last and last >= 0 and last <= 127 then state.last_program = math.floor(last) end
  local bpm = tonumber(reaper.GetExtState(M.SECTION, "bpm"))
  if bpm then
    bpm = math.floor(bpm + 0.5)
    if bpm < M.BPM_MIN then bpm = M.BPM_MIN elseif bpm > M.BPM_MAX then bpm = M.BPM_MAX end
    state.bpm = bpm
  end
  local channel = tonumber(reaper.GetExtState(M.SECTION, "channel"))
  if channel then
    channel = math.floor(channel)
    if channel < 1 then channel = 1 elseif channel > 16 then channel = 16 end
    state.channel = channel
  else
    state.channel = 1
  end
  return state
end

function M.save_value(key, value)
  reaper.SetExtState(M.SECTION, key, tostring(value), true)
end

return M
