-- @noindex

local script_path = debug.getinfo(1, "S").source:sub(2)
local script_dir = script_path:match("^(.*[\\/])")
local MG30 = dofile(script_dir .. "_lib/MG30.lua")

if not reaper.ImGui_CreateContext then
  reaper.MB(
    "Для этой панели нужен ReaImGui.\n\n" ..
    "Установи его через ReaPack:\n" ..
    "Extensions → ReaPack → Browse packages → ReaTeam Extensions → ReaImGui.\n" ..
    "После установки перезапусти REAPER.",
    "NUX MG-30",
    0
  )
  return
end

local ctx = reaper.ImGui_CreateContext("NUX MG-30 Control")
local font = reaper.ImGui_CreateFont("sans-serif")
reaper.ImGui_Attach(ctx, font)

local state = MG30.load_state()
state.channel = state.channel or 1
if not state.bpm then
  state.bpm = math.floor(reaper.Master_GetTempo() + 0.5)
  if state.bpm < MG30.BPM_MIN then state.bpm = MG30.BPM_MIN end
  if state.bpm > MG30.BPM_MAX then state.bpm = MG30.BPM_MAX end
end

local out, devname = nil, nil
local next_scan = 0
local current_program = nil
local last_input_seq = reaper.MIDI_GetRecentInputEvent(0) or 0
local next_input_poll = 0
local next_program_query = 0
local next_drum_query = 0
local next_query_guard = 0

local function scan_input_events()
  local now = reaper.time_precise()
  if now < next_input_poll then return end
  next_input_poll = now + 0.08

  local newest = reaper.MIDI_GetRecentInputEvent(0)
  if not newest or newest == 0 or newest <= last_input_seq then return end

  local events = {}
  for i = 0, 32 do
    local seq, buf = reaper.MIDI_GetRecentInputEvent(i)
    if not seq or seq == 0 or seq <= last_input_seq then break end
    events[#events + 1] = { seq = seq, buf = buf }
  end
  if #events == 0 then return end

  local changed = false
  local drum_state = nil
  for i = #events, 1, -1 do
    local program = MG30.parse_program_update(events[i].buf)
    if program then
      current_program = program
      state.last_program = program
      changed = true
    end
    local drum = MG30.parse_drum_settings(events[i].buf)
    if drum then
      drum.known = true
      drum_state = drum
    end
  end
  last_input_seq = events[1].seq
  if changed then
    MG30.save_value("last_program", current_program)
  end
  if drum_state then
    MG30.save_drum_settings(drum_state)
  end
end

local function refresh_output()
  local now = reaper.time_precise()
  if now < next_scan then return end
  next_scan = now + 0.5
  local new_out, new_name = MG30.find_output()
  if new_out ~= out then
    out, devname = new_out, new_name
    if out then
      current_program = nil
      last_input_seq = reaper.MIDI_GetRecentInputEvent(0) or 0
      next_program_query = 0
      next_drum_query = 0
    end
  else
    devname = new_name
  end
end

local function poll_program()
  if not out then return end
  scan_input_events()
  local now = reaper.time_precise()
  if now >= next_program_query and now >= next_query_guard then
    next_program_query = now + 0.75
    MG30.request_current_program(out)
    next_query_guard = now + 0.06
  end
  if now >= next_drum_query and now >= next_query_guard then
    next_drum_query = now + 1.5
    MG30.request_drum_settings(out)
    next_query_guard = now + 0.06
  end
end

local function send_program(program)
  if not out then return end
  if MG30.send_preset(out, program, state.channel) then
    current_program = program
    state.last_program = program
    MG30.save_value("last_program", program)
    next_program_query = reaper.time_precise() + 0.2
  end
end

local function sync_drum_tempo(bpm)
  if not out or not MG30.drum_follows_main() then return end
  next_query_guard = reaper.time_precise() + 0.45
  MG30.query_drum_settings_async(out, function(settings)
    if settings and out then
      MG30.send_drum_tempo(out, bpm, settings)
    end
  end, 0.5, 0.06)
end

local function send_bpm(bpm)
  if not out then return end
  state.bpm = MG30.send_bpm(out, bpm)
  MG30.save_value("bpm", state.bpm)
  sync_drum_tempo(state.bpm)
end

local function frame()
  reaper.ImGui_SetNextWindowSize(ctx, 560, 580, reaper.ImGui_Cond_FirstUseEver())
  local visible, open = reaper.ImGui_Begin(ctx, "NUX MG-30 Control", true)
  if visible then
    reaper.ImGui_PushFont(ctx, font, 15)
    refresh_output()
    poll_program()

    if out then
      reaper.ImGui_TextColored(ctx, 0x22C55EFF, "MG-30 на связи: " .. devname)
      if current_program then
        reaper.ImGui_Text(ctx, string.format("Текущий пресет на процессоре: %s (program %d)", MG30.program_label(current_program), current_program))
      else
        reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "Текущий пресет на процессоре: определяется…")
      end
    else
      reaper.ImGui_TextColored(ctx, 0xEF4444FF, "MG-30 не найден среди MIDI-выходов REAPER")
      reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "Включи NUX MG-30 output: Options → Preferences → Audio → MIDI Devices")
    end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_BeginDisabled(ctx, not out)

    reaper.ImGui_SeparatorText(ctx, "Пресеты")
    reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "Клик по кнопке сразу переключает пресет на процессоре")

    reaper.ImGui_Spacing(ctx)
    local pending_program = nil
    if reaper.ImGui_BeginChild(ctx, "##presets", 0, 300, reaper.ImGui_ChildFlags_Borders()) then
      local selected_bg = 0x16A34AFF
      local selected_hover = 0x22C55EFF
      local selected_active = 0x15803DFF

      for bank = 1, 32 do
        reaper.ImGui_Text(ctx, string.format("%02d", bank))
        for slot = 0, 3 do
          local program = (bank - 1) * 4 + slot
          local label = string.sub("ABCD", slot + 1, slot + 1)
          local selected = (current_program == program)

          reaper.ImGui_SameLine(ctx, 48 + slot * 76)
          if selected then
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), selected_bg)
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(), selected_hover)
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(), selected_active)
          end
          if reaper.ImGui_Button(ctx, label .. "##preset_" .. program, 60, 22) then
            pending_program = program
          end
          if reaper.ImGui_IsItemHovered(ctx) then
            reaper.ImGui_SetTooltip(ctx, string.format("%s  (program %d)", MG30.program_label(program), program))
          end
          if selected then
            reaper.ImGui_PopStyleColor(ctx, 3)
          end
        end
      end
      reaper.ImGui_EndChild(ctx)
    end

    if pending_program then
      send_program(pending_program)
    end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_SeparatorText(ctx, "Темп")
    reaper.ImGui_SetNextItemWidth(ctx, 120)
    local bpm_changed, bpm_value = reaper.ImGui_InputInt(ctx, "BPM", state.bpm, 1, 10)
    if bpm_changed then
      bpm_value = math.floor(bpm_value)
      if bpm_value < MG30.BPM_MIN then bpm_value = MG30.BPM_MIN end
      if bpm_value > MG30.BPM_MAX then bpm_value = MG30.BPM_MAX end
      state.bpm = bpm_value
    end
    reaper.ImGui_SameLine(ctx)
    if reaper.ImGui_Button(ctx, "Отправить BPM", 150, 24) then
      send_bpm(state.bpm)
    end
    reaper.ImGui_SameLine(ctx)
    local project_bpm = reaper.Master_GetTempo()
    if reaper.ImGui_Button(ctx, string.format("Из проекта (%.1f)", project_bpm), 190, 24) then
      send_bpm(project_bpm)
    end

    reaper.ImGui_EndDisabled(ctx)

    reaper.ImGui_Spacing(ctx)
    local drum = MG30.load_drum_settings()
    if drum.known then
      reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, string.format(
        "DRUM: %s · громкость %d · BASS %d / MIDDLE %d / TREBLE %d · темп %d BPM%s",
        drum.playing and "играет" or "стоп",
        drum.volume, drum.bass, drum.middle, drum.treble, drum.tempo,
        MG30.drum_follows_main() and " (как основной BPM)" or ""
      ))
    else
      reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "DRUM: состояние читается…")
    end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_Separator(ctx)
    reaper.ImGui_SetNextItemWidth(ctx, 90)
    local ch_changed, ch_value = reaper.ImGui_InputInt(ctx, "MIDI-канал (1-16, для пресетов)", state.channel, 1, 1)
    if ch_changed then
      ch_value = math.floor(ch_value)
      if ch_value < 1 then ch_value = 1 elseif ch_value > 16 then ch_value = 16 end
      state.channel = ch_value
      MG30.save_value("channel", ch_value)
    end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "Пресеты — MIDI Program Change, темп — SysEx (40–480 BPM).")
    reaper.ImGui_PopFont(ctx)
    reaper.ImGui_End(ctx)
  end

  if open then
    reaper.defer(frame)
  end
end

reaper.defer(frame)
