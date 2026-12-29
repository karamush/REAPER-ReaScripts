-- @noindex

local script_path = debug.getinfo(1, "S").source:sub(2)
local script_dir = script_path:match("^(.*[\\/])")
local MG30 = dofile(script_dir .. "MG30.lua")

local RUNNING_KEY = "timeline_running"

local function set_owner_toggle(on)
  local section = tonumber(reaper.GetExtState(MG30.SECTION, "timeline_owner_section"))
  local cmd = tonumber(reaper.GetExtState(MG30.SECTION, "timeline_owner_cmd"))
  if section and cmd and section >= 0 and cmd >= 0 then
    reaper.SetToggleCommandState(section, cmd, on and 1 or 0)
    reaper.RefreshToolbar2(section, cmd)
  end
end

local function is_running()
  return reaper.GetExtState(MG30.SECTION, RUNNING_KEY) == "1"
end

if not is_running() then
  set_owner_toggle(false)
  return
end

local events = {}
local last_change_count = -1

local function collect_events()
  local list = {}

  -- Project markers and regions: name must start with "MG30"
  local i = 0
  while true do
    local retval, isrgn, pos, rgnend, name = reaper.EnumProjectMarkers3(0, i)
    if retval == 0 then break end
    if name and MG30.lower(name):match("^%s*mg30") then
      local cmds = MG30.parse_directives(name)
      if cmds then
        list[#list + 1] = { time = pos, cmds = cmds, label = name }
      end
    end
    i = i + 1
  end

  -- Media items: item notes containing "MG30"
  local item_count = reaper.CountMediaItems(0)
  for idx = 0, item_count - 1 do
    local item = reaper.GetMediaItem(0, idx)
    if item then
      local _, notes = reaper.GetSetMediaItemInfo_String(item, "P_NOTES", "", false)
      if notes and notes ~= "" and MG30.lower(notes):find("mg30", 1, true) then
        local cmds = MG30.parse_directives(notes)
        if cmds then
          local mute = reaper.GetMediaItemInfo_Value(item, "B_MUTE")
          if not mute or mute == 0 then
            local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
            list[#list + 1] = { time = pos, cmds = cmds, label = "item notes" }
          end
        end
      end
    end
  end

  table.sort(list, function(a, b) return a.time < b.time end)
  return list
end

local function refresh_events()
  local change_count = reaper.GetProjectStateChangeCount(0)
  if change_count ~= last_change_count then
    last_change_count = change_count
    events = collect_events()
  end
end

local queue = {}
local next_send_at = 0

local function enqueue_commands(cmds)
  if cmds.program then
    queue[#queue + 1] = { kind = "program", value = cmds.program }
  end
  if cmds.bpm then
    queue[#queue + 1] = { kind = "bpm", value = cmds.bpm }
  end
  if cmds.loop_level then
    queue[#queue + 1] = { kind = "loop_level", value = cmds.loop_level }
  end
  if cmds.loop_action then
    queue[#queue + 1] = { kind = "loop_action", value = cmds.loop_action }
  end
end

local function fire_range(from_time, to_time)
  for _, ev in ipairs(events) do
    if ev.time > from_time + 1e-6 and ev.time <= to_time + 1e-6 then
      enqueue_commands(ev.cmds)
    end
  end
end

local function flush_queue()
  local now = reaper.time_precise()
  while #queue > 0 and now >= next_send_at do
    local item = table.remove(queue, 1)
    local out = MG30.find_output()
    if out then
      if item.kind == "program" then
        local channel = MG30.load_state().channel or 1
        MG30.send_preset(out, item.value, channel)
        MG30.save_value("last_program", item.value)
      elseif item.kind == "bpm" then
        MG30.save_value("bpm", MG30.send_bpm(out, item.value))
      elseif item.kind == "loop_level" then
        local channel = MG30.load_state().channel or 1
        MG30.save_value("loop_level", MG30.send_loop_level(out, item.value, channel))
      elseif item.kind == "loop_action" then
        local channel = MG30.load_state().channel or 1
        MG30.send_loop_action(out, item.value, channel)
      end
    end
    next_send_at = now + 0.05
    now = reaper.time_precise()
  end
end

local was_playing = false
local prev_pos = nil

local function loop()
  if not is_running() then
    set_owner_toggle(false)
    return
  end

  refresh_events()

  local play_state = reaper.GetPlayState()
  local playing = (play_state & 1) ~= 0
  local pos = reaper.GetPlayPosition()

  if playing then
    if not was_playing or not prev_pos then
      -- start playback: fire only events at the start position
      fire_range(pos - 0.05, pos)
    elseif pos < prev_pos - 1e-4 then
      -- loop wrap or backward seek: fire events at the new position
      fire_range(pos - 0.05, pos)
    elseif pos - prev_pos > 1.0 then
      -- forward seek: do not replay everything in between
      fire_range(pos - 0.05, pos)
    else
      fire_range(prev_pos, pos)
    end
    prev_pos = pos
  else
    prev_pos = pos
  end
  was_playing = playing

  flush_queue()
  reaper.defer(loop)
end

reaper.defer(loop)
