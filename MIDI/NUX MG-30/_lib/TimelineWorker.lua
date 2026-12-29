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
local pending_drum = nil
local drum_reply = nil
local drum_reply_time = 0
local last_input_seq = reaper.MIDI_GetRecentInputEvent(0) or 0
local next_input_poll = 0
local warned_drum_no_reply = false

local function poll_drum_input()
  local now = reaper.time_precise()
  if now < next_input_poll then return end
  next_input_poll = now + 0.05
  local newest = reaper.MIDI_GetRecentInputEvent(0) or 0
  if not newest or newest == 0 or newest <= last_input_seq then return end
  local evs = {}
  for i = 0, 32 do
    local seq, buf = reaper.MIDI_GetRecentInputEvent(i)
    if not seq or seq == 0 or seq <= last_input_seq then break end
    evs[#evs + 1] = { seq = seq, buf = buf }
  end
  if #evs == 0 then return end
  local newest_seq = evs[1].seq
  local latest = nil
  for i = #evs, 1, -1 do
    local parsed = MG30.parse_drum_settings(evs[i].buf)
    if parsed then latest = parsed end
  end
  last_input_seq = newest_seq
  if latest then
    MG30.save_drum_settings(latest)
    drum_reply = latest
    drum_reply_time = now
  end
end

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
  if cmds.drum_action then
    queue[#queue + 1] = { kind = "drum_action", value = cmds.drum_action }
  end
  if cmds.drum_volume ~= nil then
    queue[#queue + 1] = { kind = "drum_volume", value = cmds.drum_volume }
  end

  local wants_sysex = cmds.drum_bpm ~= nil or cmds.drum_bass ~= nil or
    cmds.drum_middle ~= nil or cmds.drum_treble ~= nil
  local drum_bpm = cmds.drum_bpm
  if cmds.drum_bpm ~= nil then
    queue[#queue + 1] = { kind = "drum_follow_main", value = false }
  elseif cmds.drum_follow_main then
    queue[#queue + 1] = { kind = "drum_follow_main", value = true }
    if cmds.bpm then
      drum_bpm = cmds.bpm
      wants_sysex = true
    else
      local st = MG30.load_state()
      local target = st.bpm
      if not target then target = math.floor(reaper.Master_GetTempo() + 0.5) end
      if target then
        drum_bpm = target
        wants_sysex = true
      end
    end
  elseif cmds.bpm and MG30.drum_follows_main() then
    drum_bpm = cmds.bpm
    wants_sysex = true
  end
  if wants_sysex then
    queue[#queue + 1] = {
      kind = "drum_sysex",
      changes = {
        bpm = drum_bpm,
        bass = cmds.drum_bass,
        middle = cmds.drum_middle,
        treble = cmds.drum_treble,
      },
    }
  end
end

local function fire_range(from_time, to_time)
  for _, ev in ipairs(events) do
    if ev.time > from_time + 1e-6 and ev.time <= to_time + 1e-6 then
      enqueue_commands(ev.cmds)
    end
  end
end

local function merge_drum_settings(base, changes)
  local s = MG30.copy_drum_settings(base or MG30.load_drum_settings(), nil)
  if changes.bpm ~= nil then s.tempo = MG30.clamp_drum_bpm(changes.bpm) end
  if changes.bass ~= nil then s.bass = changes.bass end
  if changes.middle ~= nil then s.middle = changes.middle end
  if changes.treble ~= nil then s.treble = changes.treble end
  return s
end

local function process_pending_drum(now)
  if not pending_drum then return end
  local out = MG30.find_output()
  if not out then
    pending_drum = nil
    return
  end
  if not pending_drum.requested then
    if now < next_send_at then return end
    drum_reply = nil
    MG30.request_drum_settings(out)
    pending_drum.requested = true
    pending_drum.requested_at = now
    pending_drum.deadline = now + 0.45
    next_send_at = now + 0.05
    return
  end
  local base = nil
  local ready = false
  if drum_reply and drum_reply_time and drum_reply_time >= pending_drum.requested_at then
    base = drum_reply
    ready = true
  elseif now >= pending_drum.deadline then
    base = MG30.load_drum_settings()
    ready = true
    if not base.known and not warned_drum_no_reply then
      warned_drum_no_reply = true
      reaper.ShowConsoleMsg("NUX MG-30: нет ответа 0x19; включите MG-30 MIDI input в REAPER, " ..
        "чтобы сохранять BASS/MIDDLE/TREBLE при смене темпа DRUM.\n")
    end
  end
  if not ready then return end
  if now < pending_drum.requested_at + 0.05 or now < next_send_at then return end
  local merged = merge_drum_settings(base, pending_drum.changes)
  merged.known = true
  MG30.send_drum_write(out, merged)
  pending_drum = nil
  next_send_at = now + 0.05
end

local function flush_queue()
  local now = reaper.time_precise()
  if pending_drum then
    process_pending_drum(now)
    return
  end
  while #queue > 0 and now >= next_send_at do
    local item = table.remove(queue, 1)
    local out = MG30.find_output()
    if item.kind == "drum_follow_main" then
      MG30.set_drum_follow_main(item.value)
    elseif out then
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
      elseif item.kind == "drum_action" then
        local channel = MG30.load_state().channel or 1
        MG30.send_drum_action(out, item.value, channel)
      elseif item.kind == "drum_volume" then
        local channel = MG30.load_state().channel or 1
        MG30.save_value("drum_volume", MG30.send_drum_volume(out, item.value, channel))
        local cached = MG30.load_drum_settings()
        if cached.known then
          cached.volume = item.value
          MG30.save_drum_settings(cached)
        end
      elseif item.kind == "drum_sysex" then
        pending_drum = { changes = item.changes, requested = false }
        break
      end
    end
    if item.kind ~= "drum_follow_main" then
      next_send_at = now + 0.05
    end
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

  poll_drum_input()
  flush_queue()
  reaper.defer(loop)
end

reaper.defer(loop)
