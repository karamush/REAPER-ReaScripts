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

local ctx = reaper.ImGui_CreateContext("NUX MG-30 Looper")
local font = reaper.ImGui_CreateFont("sans-serif")
reaper.ImGui_Attach(ctx, font)

local level = math.floor(tonumber(reaper.GetExtState(MG30.SECTION, "loop_level")) or 50)
if level < 0 then level = 0 elseif level > 100 then level = 100 end
local pending_level = nil
local next_level_send = 0

local out, devname = nil, nil
local next_scan = 0

local function refresh_output()
  local now = reaper.time_precise()
  if now < next_scan then return end
  next_scan = now + 0.5
  local new_out, new_name = MG30.find_output()
  out, devname = new_out, new_name
end

local function send_action(action)
  if not out then return end
  local channel = MG30.load_state().channel or 1
  MG30.send_loop_action(out, action, channel)
end

local function flush_level()
  if not out or pending_level == nil then return end
  local now = reaper.time_precise()
  if now < next_level_send then return end
  local channel = MG30.load_state().channel or 1
  MG30.send_loop_level(out, pending_level, channel)
  MG30.save_value("loop_level", pending_level)
  pending_level = nil
  next_level_send = now + 0.06
end

local function frame()
  reaper.ImGui_SetNextWindowSize(ctx, 390, 265, reaper.ImGui_Cond_FirstUseEver())
  local visible, open = reaper.ImGui_Begin(ctx, "NUX MG-30 Looper", true)
  if visible then
    reaper.ImGui_PushFont(ctx, font, 15)
    refresh_output()

    if out then
      reaper.ImGui_TextColored(ctx, 0x22C55EFF, "MG-30 на связи: " .. devname)
    else
      reaper.ImGui_TextColored(ctx, 0xEF4444FF, "MG-30 не найден среди MIDI-выходов REAPER")
      reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "Включи NUX MG-30 output: Options → Preferences → Audio → MIDI Devices")
    end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_SeparatorText(ctx, "Лупер")
    reaper.ImGui_BeginDisabled(ctx, not out)

    if reaper.ImGui_Button(ctx, "REC / PLAY / DUB", 150, 34) then send_action("rec") end
    reaper.ImGui_SameLine(ctx)
    if reaper.ImGui_Button(ctx, "STOP", 80, 34) then send_action("stop") end

    if reaper.ImGui_Button(ctx, "CLEAR", 110, 30) then send_action("clear") end
    reaper.ImGui_SameLine(ctx)
    if reaper.ImGui_Button(ctx, "UNDO / REDO", 130, 30) then send_action("undo") end

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_SeparatorText(ctx, "Громкость лупа (LEVEL)")
    reaper.ImGui_SetNextItemWidth(ctx, 260)
    local changed, value = reaper.ImGui_SliderInt(ctx, "##looper_level", level, 0, 100)
    if changed then
      level = math.floor(value)
      pending_level = level
    end
    reaper.ImGui_SameLine(ctx)
    reaper.ImGui_Text(ctx, string.format("%d", level))

    reaper.ImGui_EndDisabled(ctx)

    reaper.ImGui_Spacing(ctx)
    reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "REC/PLAY/DUB — одна кнопка: запись → воспроизведение → овердаб.")
    reaper.ImGui_TextColored(ctx, 0x9CA3AFFF, "UNDO работает, когда есть даблы; повторное нажатие возвращает дабл.")
    reaper.ImGui_PopFont(ctx)
    reaper.ImGui_End(ctx)
  end

  flush_level()
  if open then
    reaper.defer(frame)
  end
end

reaper.defer(frame)
