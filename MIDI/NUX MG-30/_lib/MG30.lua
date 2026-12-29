-- @noindex

local M = {}

M.SECTION = "NUX_MG30"
M.BPM_MIN = 40
M.BPM_MAX = 480
M.DRUM_MIN_BPM = 30
M.DRUM_MAX_BPM = 480
M.DRUM_CC_PLAY = 81
M.DRUM_CC_PATTERN = 82
M.DRUM_CC_VOLUME = 83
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

local function clamp_int(value, lo, hi, default)
  local v = tonumber(value)
  if not v then return default end
  v = math.floor(v + 0.5)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

function M.clamp_drum_bpm(value)
  return clamp_int(value, M.DRUM_MIN_BPM, M.DRUM_MAX_BPM, 120)
end

function M.default_drum_settings()
  return {
    known = false,
    playing = false,
    pattern = 0,
    volume = 50,
    bass = 50,
    middle = 50,
    treble = 50,
    tempo = 120,
  }
end

local function read_ext_int(key, default, lo, hi)
  local raw = reaper.GetExtState(M.SECTION, key)
  if raw == nil or raw == "" then return default end
  return clamp_int(raw, lo, hi, default)
end

function M.load_drum_settings()
  local s = M.default_drum_settings()
  s.known = reaper.GetExtState(M.SECTION, "drum_known") == "1"
  s.playing = reaper.GetExtState(M.SECTION, "drum_playing") == "1"
  s.pattern = read_ext_int("drum_pattern", 0, 0, 127)
  s.volume = read_ext_int("drum_volume", 50, 0, 100)
  s.bass = read_ext_int("drum_bass", 50, 0, 100)
  s.middle = read_ext_int("drum_middle", 50, 0, 100)
  s.treble = read_ext_int("drum_treble", 50, 0, 100)
  s.tempo = clamp_int(read_ext_int("drum_tempo", 120, M.DRUM_MIN_BPM, M.DRUM_MAX_BPM),
    M.DRUM_MIN_BPM, M.DRUM_MAX_BPM, 120)
  return s
end

function M.save_drum_settings(s)
  if not s then return end
  s.known = true
  M.save_value("drum_known", "1")
  M.save_value("drum_playing", s.playing and "1" or "0")
  M.save_value("drum_pattern", clamp_int(s.pattern, 0, 127, 0))
  M.save_value("drum_volume", clamp_int(s.volume, 0, 100, 50))
  M.save_value("drum_bass", clamp_int(s.bass, 0, 100, 50))
  M.save_value("drum_middle", clamp_int(s.middle, 0, 100, 50))
  M.save_value("drum_treble", clamp_int(s.treble, 0, 100, 50))
  M.save_value("drum_tempo", M.clamp_drum_bpm(s.tempo))
end

function M.drum_follows_main()
  local v = reaper.GetExtState(M.SECTION, "drum_follow_main")
  if v == nil or v == "" then return true end
  return v == "1"
end

function M.set_drum_follow_main(enabled)
  M.save_value("drum_follow_main", enabled and "1" or "0")
end

function M.request_drum_settings(out)
  if not out then return false end
  reaper.SendMIDIMessageToHardware(out, string.char(0xF0, 0x43, 0x58, 0x70, 0x19, 0x00, 0xF7))
  return true
end

function M.parse_drum_settings(buf)
  if not buf or #buf < 15 then return nil end
  local b = { buf:byte(1, #buf) }
  if b[1] ~= 0xF0 or b[2] ~= 0x43 or b[3] ~= 0x58 or b[4] ~= 0x70 or
     b[5] ~= 0x19 or b[6] ~= 0x02 or b[#b] ~= 0xF7 then
    return nil
  end
  return {
    known = true,
    playing = b[7] ~= 0,
    pattern = b[8],
    volume = b[9],
    bass = b[10],
    middle = b[11],
    treble = b[12],
    tempo = b[13] * 128 + b[14],
  }
end

function M.build_drum_write(settings)
  local s = settings or M.load_drum_settings()
  local tempo = M.clamp_drum_bpm(s.tempo)
  return string.char(
    0xF0, 0x43, 0x58, 0x70, 0x19, 0x01,
    s.playing and 1 or 0,
    clamp_int(s.pattern, 0, 127, 0),
    clamp_int(s.volume, 0, 100, 50),
    clamp_int(s.bass, 0, 100, 50),
    clamp_int(s.middle, 0, 100, 50),
    clamp_int(s.treble, 0, 100, 50),
    math.floor(tempo / 128) % 128,
    tempo % 128,
    0xF7
  )
end

function M.send_drum_write(out, settings)
  if not out or not settings then return false end
  reaper.SendMIDIMessageToHardware(out, M.build_drum_write(settings))
  M.save_drum_settings(settings)
  return true
end

function M.copy_drum_settings(settings, overrides)
  local s = {}
  local base = settings or M.load_drum_settings()
  for k, v in pairs(base) do s[k] = v end
  if overrides then
    for k, v in pairs(overrides) do s[k] = v end
  end
  s.known = true
  return s
end

function M.send_drum_tempo(out, bpm, settings)
  if not out then return nil end
  local tempo = M.clamp_drum_bpm(bpm)
  local s = M.copy_drum_settings(settings, { tempo = tempo })
  M.send_drum_write(out, s)
  return tempo
end

function M.send_drum_tone(out, bass, middle, treble, settings)
  if not out then return nil end
  local s = M.copy_drum_settings(settings, {
    bass = clamp_int(bass, 0, 100, 50),
    middle = clamp_int(middle, 0, 100, 50),
    treble = clamp_int(treble, 0, 100, 50),
  })
  M.send_drum_write(out, s)
  return s
end

function M.send_drum_volume(out, volume, channel)
  if not out then return nil end
  volume = clamp_int(volume, 0, 100, 50)
  M.send_cc(out, channel or 1, M.DRUM_CC_VOLUME, volume)
  return volume
end

function M.send_drum_action(out, action, channel)
  if not out then return false end
  local a = tostring(action or ""):lower()
  local value = nil
  if a == "start" or a == "play" or a == "on" or a == "1" or action == true then
    value = 1
  elseif a == "stop" or a == "off" or a == "0" or action == false then
    value = 0
  end
  if value == nil then return false end
  M.send_cc(out, channel or 1, M.DRUM_CC_PLAY, value)
  local s = M.load_drum_settings()
  s.playing = (value == 1)
  if s.known then M.save_drum_settings(s) end
  return true
end

function M.query_drum_settings_async(out, callback, timeout, initial_delay)
  timeout = timeout or 0.45
  initial_delay = initial_delay or 0.06
  local start = reaper.time_precise()
  local request_at = start + initial_delay
  local requested = false
  local request_time = 0
  local found = nil
  local found_time = 0
  local last_seq = reaper.MIDI_GetRecentInputEvent(0) or 0
  local next_scan = 0
  local function step()
    local now = reaper.time_precise()
    if now >= next_scan then
      next_scan = now + 0.04
      local newest = reaper.MIDI_GetRecentInputEvent(0) or 0
      if newest and newest > last_seq then
        local events = {}
        for i = 0, 32 do
          local seq, buf = reaper.MIDI_GetRecentInputEvent(i)
          if not seq or seq == 0 or seq <= last_seq then break end
          events[#events + 1] = { seq = seq, buf = buf }
        end
        if #events > 0 then
          for i = #events, 1, -1 do
            local parsed = M.parse_drum_settings(events[i].buf)
            if parsed then
              found = parsed
              found_time = now
            end
          end
          last_seq = events[1].seq
        end
      end
    end
    if not requested and now >= request_at then
      if M.request_drum_settings(out) then
        requested = true
        request_time = now
      end
    end
    if found and requested and found_time >= request_time and now >= request_time + 0.06 then
      M.save_drum_settings(found)
      callback(found, true)
      return
    end
    if now - start >= timeout then
      local cached = M.load_drum_settings()
      if cached.known then
        callback(cached, false)
      else
        callback(nil, false)
      end
      return
    end
    reaper.defer(step)
  end
  reaper.defer(step)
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
--   "MG30: bpm 120, drum tempo 140"
--   "MG30: drum volume 0, drum start"
--   "MG30: drum bass 40, middle 50, treble 60"
--   "MG30: drum tempo main"
--   "MG30: loop rec, loop level 60"
--   "MG30 07A"
-- If main bpm is set without a separate drum tempo, the drum machine follows
-- the main tempo unless it has been switched to a custom tempo earlier.
function M.parse_directives(text)
  if not text or text == "" then return nil end
  local s = M.lower(text)
  local result = {}
  local rest = s

  local function take_number(patterns, lo, hi)
    for _, pat in ipairs(patterns) do
      local v = rest:match(pat)
      if v then
        rest = rest:gsub(pat, " ", 1)
        local n = tonumber(v)
        if n then
          n = math.floor(n + 0.5)
          if n < lo then n = lo elseif n > hi then n = hi end
          return n
        end
      end
    end
    return nil
  end

  local function take_flag(patterns)
    for _, pat in ipairs(patterns) do
      if rest:find(pat) then
        rest = rest:gsub(pat, " ", 1)
        return true
      end
    end
    return false
  end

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

  -- Drum directives are extracted before main bpm/loop volume so
  -- "drum tempo 140" and "drum volume 0" are not mistaken for them.
  local has_drum = s:find("drum", 1, true) ~= nil
  local drum_follow = take_flag({
    "drum%s+tempo%s*[:=]?%s*main%f[%W]",
    "drum%s+tempo%s*[:=]?%s*auto%f[%W]",
    "drum%s+tempo%s*[:=]?%s*follow%f[%W]",
    "drum%s+bpm%s*[:=]?%s*main%f[%W]",
    "drum%s+bpm%s*[:=]?%s*auto%f[%W]",
    "drum%s+follow%s+main%f[%W]",
    "drum%s+темп%s*[:=]?%s*основн",
    "drum%s+темп%s*[:=]?%s*авто%f[%W]",
  })
  local drum_bpm = take_number({
    "drum%s+tempo%s*[:=]?%s*(%d+)",
    "drum%s+bpm%s*[:=]?%s*(%d+)",
    "drum%s+темп%s*[:=]?%s*(%d+)",
  }, M.DRUM_MIN_BPM, M.DRUM_MAX_BPM)
  local drum_volume = take_number({
    "drum%s+volume%s*[:=]?%s*(%d+)",
    "drum%s+level%s*[:=]?%s*(%d+)",
    "drum%s+громкость%s*[:=]?%s*(%d+)",
    "drum%s+уровень%s*[:=]?%s*(%d+)",
  }, 0, 100)
  local drum_bass = take_number({
    "drum%s+bass%s*[:=]?%s*(%d+)",
    "drum%s+бас%s*[:=]?%s*(%d+)",
  }, 0, 100)
  local drum_middle = take_number({
    "drum%s+middle%s*[:=]?%s*(%d+)",
    "drum%s+mid%s*[:=]?%s*(%d+)",
    "drum%s+середина%s*[:=]?%s*(%d+)",
  }, 0, 100)
  local drum_treble = take_number({
    "drum%s+treble%s*[:=]?%s*(%d+)",
    "drum%s+high%s*[:=]?%s*(%d+)",
    "drum%s+высокие%s*[:=]?%s*(%d+)",
  }, 0, 100)
  if has_drum then
    if drum_volume == nil and not s:find("loop", 1, true) then
      drum_volume = take_number({
        "volume%s*[:=]?%s*(%d+)",
        "level%s*[:=]?%s*(%d+)",
        "громкость%s*[:=]?%s*(%d+)",
        "уровень%s*[:=]?%s*(%d+)",
      }, 0, 100)
    end
    if drum_bass == nil then
      drum_bass = take_number({
        "bass%s*[:=]?%s*(%d+)",
        "бас%s*[:=]?%s*(%d+)",
      }, 0, 100)
    end
    if drum_middle == nil then
      drum_middle = take_number({
        "middle%s*[:=]?%s*(%d+)",
        "mid%s*[:=]?%s*(%d+)",
        "середина%s*[:=]?%s*(%d+)",
      }, 0, 100)
    end
    if drum_treble == nil then
      drum_treble = take_number({
        "treble%s*[:=]?%s*(%d+)",
        "high%s*[:=]?%s*(%d+)",
        "высокие%s*[:=]?%s*(%d+)",
      }, 0, 100)
    end
  end
  if drum_follow then result.drum_follow_main = true end
  if drum_bpm ~= nil then result.drum_bpm = drum_bpm end
  if drum_volume ~= nil then result.drum_volume = drum_volume end
  if drum_bass ~= nil then result.drum_bass = drum_bass end
  if drum_middle ~= nil then result.drum_middle = drum_middle end
  if drum_treble ~= nil then result.drum_treble = drum_treble end

  local drum_action = nil
  if s:match("drum%s+start%f[%W]") or s:match("drum%s+play%f[%W]") or
     s:match("drum%s+on%f[%W]") or s:match("drum%s+старт") or s:match("drum%s+играть") then
    drum_action = "start"
  elseif s:match("drum%s+stop%f[%W]") or s:match("drum%s+off%f[%W]") or s:match("drum%s+стоп") then
    drum_action = "stop"
  end
  if drum_action then result.drum_action = drum_action end

  local bpm = rest:match("bpm%s*[:=]?%s*(%d+)")
    or rest:match("tempo%s*[:=]?%s*(%d+)")
    or rest:match("темп%s*[:=]?%s*(%d+)")
    or rest:match("(%d+)%s*bpm")
  if bpm then result.bpm = tonumber(bpm) end

  if rest:match("loop%s+rec%f[%W]") then
    result.loop_action = "rec"
  elseif rest:match("loop%s+record%f[%W]") then
    result.loop_action = "rec"
  elseif rest:match("loop%s+play%f[%W]") then
    result.loop_action = "play"
  elseif rest:match("loop%s+dub%f[%W]") then
    result.loop_action = "dub"
  elseif rest:match("loop%s+stop%f[%W]") then
    result.loop_action = "stop"
  elseif rest:match("loop%s+clear%f[%W]") then
    result.loop_action = "clear"
  elseif rest:match("loop%s+undo%f[%W]") then
    result.loop_action = "undo"
  elseif rest:match("loop%s+redo%f[%W]") then
    result.loop_action = "redo"
  end

  local loop_level = rest:match("loop%s+level%s*[:=]?%s*(%d+)")
    or rest:match("loop%s+volume%s*[:=]?%s*(%d+)")
    or rest:match("loop%s+громкость%s*[:=]?%s*(%d+)")
    or rest:match("loop%s+уровень%s*[:=]?%s*(%d+)")
  if not loop_level and (rest:find("loop", 1, true) or result.loop_action) then
    loop_level = rest:match("level%s*[:=]?%s*(%d+)")
      or rest:match("volume%s*[:=]?%s*(%d+)")
      or rest:match("громкость%s*[:=]?%s*(%d+)")
      or rest:match("уровень%s*[:=]?%s*(%d+)")
  end
  if loop_level then
    local v = math.floor(tonumber(loop_level) or 50)
    if v < 0 then v = 0 elseif v > 100 then v = 100 end
    result.loop_level = v
  end

  if result.program or result.bpm or result.loop_action or result.loop_level or
     result.drum_action or result.drum_bpm ~= nil or result.drum_volume ~= nil or
     result.drum_bass ~= nil or result.drum_middle ~= nil or result.drum_treble ~= nil or
     result.drum_follow_main then
    return result
  end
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
