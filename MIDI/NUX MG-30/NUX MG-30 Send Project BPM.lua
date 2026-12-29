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

local bpm = MG30.send_bpm(out, reaper.Master_GetTempo())
MG30.save_value("bpm", bpm)

-- DRUM follows the main BPM unless a separate tempo was set for it.
if MG30.drum_follows_main() then
  MG30.query_drum_settings_async(out, function(settings)
    if settings then
      MG30.send_drum_tempo(out, bpm, settings)
    end
  end, 0.6, 0.06)
end
