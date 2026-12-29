-- @noindex

local script_path = debug.getinfo(1, "S").source:sub(2)
local script_dir = script_path:match("^(.*[\\/])")
local MG30 = dofile(script_dir .. "_lib/MG30.lua")

local out = MG30.find_output()
if not out then
  reaper.MB(
    "NUX MG-30 не найден среди включённых MIDI-выходов REAPER.\n" ..
    "Проверь: Options → Preferences → Audio → MIDI Devices → NUX MG-30 (output).",
    "NUX MG-30",
    0
  )
  return
end

local current = math.floor(tonumber(reaper.GetExtState(MG30.SECTION, "drum_volume")) or 50)
if current < 0 then current = 0 elseif current > 100 then current = 100 end

local ok, ret = reaper.GetUserInputs("NUX MG-30 Drum Volume", 1, "Громкость DRUM 0-100 (0 = визуальный метроном),extrawidth=240", tostring(current))
if not ok then return end
local value = tonumber(ret)
if not value then
  reaper.MB("Введи число от 0 до 100.", "NUX MG-30", 0)
  return
end
value = math.floor(value + 0.5)
if value < 0 then value = 0 elseif value > 100 then value = 100 end

local channel = MG30.load_state().channel or 1
MG30.send_drum_volume(out, value, channel)
local cached = MG30.load_drum_settings()
if cached.known then
  cached.volume = value
  MG30.save_drum_settings(cached)
end
