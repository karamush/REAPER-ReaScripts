-- @noindex

local script_path = debug.getinfo(1, "S").source:sub(2)
local script_dir = script_path:match("^(.*[\\/])")
local MG30 = dofile(script_dir .. "_lib/MG30.lua")

local _, _, section_id, cmd_id = reaper.get_action_context()
local has_action = section_id and section_id >= 0 and cmd_id and cmd_id >= 0

local function set_toggle(on)
  if has_action then
    reaper.SetToggleCommandState(section_id, cmd_id, on and 1 or 0)
    reaper.RefreshToolbar2(section_id, cmd_id)
  end
end

local RUNNING_KEY = "timeline_running"

-- Re-running this short-lived action toggles the background worker off.
if reaper.GetExtState(MG30.SECTION, RUNNING_KEY) == "1" then
  reaper.SetExtState(MG30.SECTION, RUNNING_KEY, "0", false)
  set_toggle(false)
  return
end

if not MG30.find_output() then
  reaper.MB(
    "NUX MG-30 не найден среди включённых MIDI-выходов REAPER.\n" ..
    "Проверь: Options → Preferences → Audio → MIDI Devices → NUX MG-30 (output).",
    "NUX MG-30",
    0
  )
  set_toggle(false)
  return
end

-- Store the action context so the worker can update/clear the toggle state.
reaper.SetExtState(MG30.SECTION, "timeline_owner_section", has_action and tostring(section_id) or "", false)
reaper.SetExtState(MG30.SECTION, "timeline_owner_cmd", has_action and tostring(cmd_id) or "", false)

reaper.SetExtState(MG30.SECTION, RUNNING_KEY, "1", false)
set_toggle(true)

local worker_path = script_dir .. "_lib/TimelineWorker.lua"
local worker_cmd = reaper.AddRemoveReaScript(true, 0, worker_path, false)
if worker_cmd and worker_cmd > 0 then
  reaper.Main_OnCommand(worker_cmd, 0)
else
  reaper.SetExtState(MG30.SECTION, RUNNING_KEY, "0", false)
  set_toggle(false)
  reaper.MB(
    "Не удалось запустить фоновый скрипт NUX MG-30 Timeline:\n" .. worker_path,
    "NUX MG-30",
    0
  )
end
