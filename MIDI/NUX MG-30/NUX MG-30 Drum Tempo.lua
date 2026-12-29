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

local cached = MG30.load_drum_settings()
local current = MG30.drum_follows_main() and (MG30.load_state().bpm or 120) or cached.tempo

local ok, ret = reaper.GetUserInputs(
  "NUX MG-30 Drum Tempo",
  1,
  "Темп DRUM 30-480 (main/auto = следовать основному BPM),extrawidth=330",
  tostring(current)
)
if not ok then return end
local text = tostring(ret or ""):match("^%s*(.-)%s*$")
local lower = MG30.lower(text)

local function send_main_follow()
  local main_bpm = MG30.load_state().bpm or reaper.Master_GetTempo()
  main_bpm = math.floor((tonumber(main_bpm) or 120) + 0.5)
  if main_bpm < MG30.BPM_MIN then main_bpm = MG30.BPM_MIN end
  if main_bpm > MG30.BPM_MAX then main_bpm = MG30.BPM_MAX end
  MG30.set_drum_follow_main(true)
  MG30.query_drum_settings_async(out, function(settings)
    if settings then
      MG30.send_drum_tempo(out, main_bpm, settings)
    end
  end, 0.6, 0.06)
end

if lower == "main" or lower == "auto" or lower == "основной" or lower == "авто" then
  send_main_follow()
  return
end

local value = tonumber(text)
if not value then
  reaper.MB("Введи число от 30 до 480, либо main/auto.", "NUX MG-30", 0)
  return
end
value = math.floor(value + 0.5)
if value < MG30.DRUM_MIN_BPM then value = MG30.DRUM_MIN_BPM end
if value > MG30.DRUM_MAX_BPM then value = MG30.DRUM_MAX_BPM end

MG30.set_drum_follow_main(false)
MG30.query_drum_settings_async(out, function(settings)
  if settings then
    MG30.send_drum_tempo(out, value, settings)
  end
end, 0.6, 0.06)
