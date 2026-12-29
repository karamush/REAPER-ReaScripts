-- @noindex
-- ReaMix bridge command handlers.
-- Loaded with: local commands = dofile(ROOT .. "/lua/handlers.lua")({ json = json, log = log })
-- Returns a table: commands[name] = { fn = function(args) ... end, undo = "description"|nil, refresh = bool }

return function(env)
  local json = env.json
  local obj = json.object
  local NULL = json.null
  local log = env.log or function() end
  local LN10 = math.log(10)

  local commands = {}

  local function reg(name, fn, opts)
    opts = opts or {}
    commands[name] = {
      fn = fn,
      undo = opts.undo or nil,
      refresh = opts.refresh or false,
    }
  end

  ------------------------------------------------------------------------------
  -- Generic helpers
  ------------------------------------------------------------------------------

  local function is_set(t, k)
    return t[k] ~= nil and t[k] ~= NULL
  end

  local function num(v, name)
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
      error((name or "value") .. " must be a finite number", 0)
    end
    return v
  end

  local function opt_num(t, k, default)
    if not is_set(t, k) then return default end
    return num(t[k], k)
  end

  local function opt_int(t, k, default)
    if not is_set(t, k) then return default end
    local v = num(t[k], k)
    if v ~= math.floor(v) then error(k .. " must be an integer", 0) end
    return v
  end

  local function opt_str(t, k, default)
    if not is_set(t, k) then return default end
    if type(t[k]) ~= "string" then error(k .. " must be a string", 0) end
    return t[k]
  end

  local function opt_bool(t, k, default)
    if not is_set(t, k) then return default end
    return t[k] and true or false
  end

  local function lin_to_db(v)
    if type(v) ~= "number" or v ~= v or v <= 0 then return nil end
    return 20 * math.log(v) / LN10
  end

  local function db_to_lin(db)
    return 10 ^ (num(db, "db") / 20)
  end

  local function has_bit(v, bit)
    return math.floor(v / bit) % 2 == 1
  end

  local function bool_val(v, default)
    if v == nil or v == NULL then return default end
    if type(v) == "boolean" then return v end
    if type(v) == "number" then return v ~= 0 end
    if type(v) == "string" then
      local s = v:lower()
      if s == "true" or s == "1" or s == "yes" or s == "on" then return true end
      if s == "false" or s == "0" or s == "no" or s == "off" then return false end
    end
    error("expected boolean, got " .. tostring(v), 0)
  end

  local PROJ = 0

  local function master_track()
    return reaper.GetMasterTrack(PROJ)
  end

  local function track_count()
    return reaper.CountTracks(PROJ)
  end

  local function strip_guid(g)
    if type(g) ~= "string" then return nil end
    return g:gsub("[{}]", ""):lower()
  end

  -- Track selector: 1-based number, GUID string (with or without braces), or "master".
  -- Returns track, index (1-based, 0 for master), guid.
  local function resolve_track(sel)
    if sel == "master" then
      return master_track(), 0, "master"
    end
    if type(sel) == "number" then
      if sel ~= math.floor(sel) or sel < 1 or sel > track_count() then
        error(string.format("track index out of range: %s (tracks: 1..%d)", tostring(sel), track_count()), 0)
      end
      local tr = reaper.GetTrack(PROJ, sel - 1)
      return tr, sel, reaper.GetTrackGUID(tr)
    elseif type(sel) == "string" then
      local want = strip_guid(sel)
      for i = 0, track_count() - 1 do
        local tr = reaper.GetTrack(PROJ, i)
        if strip_guid(reaper.GetTrackGUID(tr)) == want then
          return tr, i + 1, reaper.GetTrackGUID(tr)
        end
      end
      error("track not found by GUID: " .. sel, 0)
    end
    error("invalid track selector (use 1-based track number, GUID, or \"master\")", 0)
  end

  local function track_name(tr)
    local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
    return name or ""
  end

  local function color_rgb(color)
    if not color or color == 0 then return { 0, 0, 0 } end
    local r, g, b = reaper.ColorFromNative(color)
    return { r, g, b }
  end

  local function fx_count(tr)
    return reaper.TrackFX_GetCount(tr)
  end

  ------------------------------------------------------------------------------
  -- Track info
  ------------------------------------------------------------------------------

  local function track_info(tr, index1)
    local is_master = index1 == 0
    local vol = reaper.GetMediaTrackInfo_Value(tr, "D_VOL")
    local pan = reaper.GetMediaTrackInfo_Value(tr, "D_PAN")
    local mute = reaper.GetMediaTrackInfo_Value(tr, "B_MUTE") ~= 0
    local color = reaper.GetTrackColor(tr)
    local info = obj({
      index = index1,
      is_master = is_master,
      guid = reaper.GetTrackGUID(tr),
      name = is_master and "MASTER" or track_name(tr),
      vol_lin = vol,
      vol_db = lin_to_db(vol),
      pan = pan,
      mute = mute,
      color = color,
      color_rgb = color_rgb(color),
      fx_count = fx_count(tr),
    })
    if not is_master then
      info.solo = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO")
      info.selected = reaper.GetMediaTrackInfo_Value(tr, "I_SELECTED") ~= 0
      info.folder_depth = reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH")
      info.folder_compact = reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERCOMPACT")
      info.nchan = reaper.GetMediaTrackInfo_Value(tr, "I_NCHAN")
      info.recarm = reaper.GetMediaTrackInfo_Value(tr, "I_RECARM") ~= 0
      info.recmon = reaper.GetMediaTrackInfo_Value(tr, "I_RECMON")
      info.recinput = reaper.GetMediaTrackInfo_Value(tr, "I_RECINPUT")
      info.automode = reaper.GetMediaTrackInfo_Value(tr, "I_AUTOMODE")
      info.item_count = reaper.CountTrackMediaItems(tr)
      local ok_sends, n_sends = pcall(reaper.GetTrackNumSends, tr, 0)
      info.send_count = ok_sends and n_sends or 0
    else
      info.item_count = 0
      info.send_count = 0
    end
    return info
  end

  ------------------------------------------------------------------------------
  -- FX info
  ------------------------------------------------------------------------------

  local function resolve_fx(tr, sel)
    local count = fx_count(tr)
    if type(sel) == "number" then
      if sel ~= math.floor(sel) or sel < 0 or sel >= count then
        error(string.format("fx index out of range: %s (fx count: %d, indexes 0..%d)", tostring(sel), count, count - 1), 0)
      end
      return sel
    elseif type(sel) == "string" then
      for i = 0, count - 1 do
        local _, name = reaper.TrackFX_GetFXName(tr, i, "")
        if name == sel then return i end
      end
      error("fx not found by exact name: " .. sel, 0)
    end
    error("invalid fx selector (use 0-based index or exact name)", 0)
  end

  local function fx_info(tr, fx)
    local _, name = reaper.TrackFX_GetFXName(tr, fx, "")
    local enabled = reaper.TrackFX_GetEnabled(tr, fx)
    local offline = false
    if reaper.TrackFX_GetOffline then offline = reaper.TrackFX_GetOffline(tr, fx) end
    local _, preset = reaper.TrackFX_GetPreset(tr, fx, "")
    local preset_index, preset_count = nil, nil
    if reaper.TrackFX_GetPresetIndex then
      local pi, pc = reaper.TrackFX_GetPresetIndex(tr, fx)
      preset_index, preset_count = pi, pc
    end
    local param_count = reaper.TrackFX_GetNumParams(tr, fx)
    return obj({
      index = fx,
      name = name,
      enabled = enabled,
      bypassed = not enabled,
      offline = offline,
      is_instrument = reaper.TrackFX_GetInstrument(tr) == fx,
      param_count = param_count,
      preset = preset,
      preset_index = preset_index,
      preset_count = preset_count,
    })
  end

  local function param_info(tr, fx, p)
    local _, pname = reaper.TrackFX_GetParamName(tr, fx, p, "")
    local value, minv, maxv, midv = reaper.TrackFX_GetParamEx(tr, fx, p)
    local _, formatted = reaper.TrackFX_GetFormattedParamValue(tr, fx, p, "")
    local normalized = reaper.TrackFX_GetParamNormalized(tr, fx, p)
    local has_steps, step, smallstep, largestep, istoggle = reaper.TrackFX_GetParameterStepSizes(tr, fx, p)
    return obj({
      index = p,
      name = pname,
      value = value,
      normalized = normalized,
      min = minv,
      max = maxv,
      mid = midv,
      formatted = formatted,
      step = has_steps and step or nil,
      small_step = has_steps and smallstep or nil,
      large_step = has_steps and largestep or nil,
      is_toggle = has_steps and istoggle or false,
    })
  end

  local function resolve_param(tr, fx, sel)
    local n = reaper.TrackFX_GetNumParams(tr, fx)
    if type(sel) == "number" then
      if sel ~= math.floor(sel) or sel < 0 or sel >= n then
        error(string.format("param index out of range: %s (param count: %d, indexes 0..%d)", tostring(sel), n, n - 1), 0)
      end
      return sel
    elseif type(sel) == "string" then
      for p = 0, n - 1 do
        local _, pname = reaper.TrackFX_GetParamName(tr, fx, p, "")
        if pname == sel then return p end
      end
      error("param not found by exact name: " .. sel, 0)
    end
    error("invalid param selector (use 0-based index or exact name)", 0)
  end

  local function set_fx_param(tr, fx, p, args)
    local has_raw = is_set(args, "value")
    local has_norm = is_set(args, "normalized")
    if has_raw == has_norm then
      error("provide exactly one of args.value (raw) or args.normalized (0..1)", 0)
    end
    if has_norm then
      local nv = num(args.normalized, "normalized")
      if nv < 0 then nv = 0 elseif nv > 1 then nv = 1 end
      reaper.TrackFX_SetParamNormalized(tr, fx, p, nv)
    else
      reaper.TrackFX_SetParam(tr, fx, p, num(args.value, "value"))
    end
    return param_info(tr, fx, p)
  end

  ------------------------------------------------------------------------------
  -- Sends
  ------------------------------------------------------------------------------

  local function track_index_by_ptr(ptr)
    if not ptr then return nil end
    for i = 0, track_count() - 1 do
      if reaper.GetTrack(PROJ, i) == ptr then return i + 1 end
    end
    return nil
  end

  local function send_info(tr, idx)
    local dest = nil
    local ok, d = pcall(reaper.GetTrackSendInfo_Value, tr, 0, idx, "P_DESTTRACK")
    if ok then dest = d end
    local dest_index, dest_guid, dest_name = nil, nil, nil
    if dest ~= nil and type(dest) == "userdata" then
      local okv, valid = pcall(reaper.ValidatePtr2, PROJ, dest, "MediaTrack*")
      if okv and valid then
        dest_index = track_index_by_ptr(dest)
        dest_guid = reaper.GetTrackGUID(dest)
        dest_name = track_name(dest)
      end
    end
    local function gv(parm)
      local okv, v = pcall(reaper.GetTrackSendInfo_Value, tr, 0, idx, parm)
      if okv then return v end
      return nil
    end
    local vol = gv("D_VOL")
    return obj({
      index = idx,
      dest_index = dest_index,
      dest_guid = dest_guid,
      dest_name = dest_name,
      vol_lin = vol,
      vol_db = lin_to_db(vol),
      pan = gv("D_PAN"),
      mute = gv("B_MUTE") ~= 0,
      phase = gv("B_PHASE") ~= 0,
      mono = gv("B_MONO") ~= 0,
      mode = gv("I_SENDMODE"),
      src_chan = gv("I_SRCCHAN"),
      dst_chan = gv("I_DSTCHAN"),
      midi_flags = gv("I_MIDIFLAGS"),
    })
  end

  local function set_send_fields(tr, idx, args)
    local function setv(parm, v)
      local ok = reaper.SetTrackSendInfo_Value(tr, 0, idx, parm, v)
      if not ok then error("SetTrackSendInfo_Value failed for " .. parm, 0) end
    end
    if is_set(args, "vol_lin") and is_set(args, "vol_db") then
      error("provide only one of vol_lin / vol_db", 0)
    end
    if is_set(args, "vol_lin") then
      local v = num(args.vol_lin, "vol_lin")
      if v < 0 then error("vol_lin must be >= 0", 0) end
      setv("D_VOL", v)
    elseif is_set(args, "vol_db") then
      setv("D_VOL", db_to_lin(args.vol_db))
    end
    if is_set(args, "pan") then setv("D_PAN", num(args.pan, "pan")) end
    if is_set(args, "mute") then setv("B_MUTE", bool_val(args.mute) and 1 or 0) end
    if is_set(args, "phase") then setv("B_PHASE", bool_val(args.phase) and 1 or 0) end
    if is_set(args, "mono") then setv("B_MONO", bool_val(args.mono) and 1 or 0) end
    if is_set(args, "mode") then
      local mode = args.mode
      if type(mode) == "string" then
        local map = { post = 0, ["post-fader"] = 0, pre_fx = 1, ["pre-fx"] = 1, pre_receive = 8, ["pre-receive"] = 8, post_fx = 3, ["post-fx"] = 3 }
        mode = map[mode:lower()]
        if mode == nil then error("unknown send mode: " .. tostring(args.mode), 0) end
      end
      setv("I_SENDMODE", num(mode, "mode"))
    end
    if is_set(args, "src_chan") then setv("I_SRCCHAN", num(args.src_chan, "src_chan")) end
    if is_set(args, "dst_chan") then setv("I_DSTCHAN", num(args.dst_chan, "dst_chan")) end
    if is_set(args, "midi_flags") then setv("I_MIDIFLAGS", num(args.midi_flags, "midi_flags")) end
  end

  ------------------------------------------------------------------------------
  -- Items
  ------------------------------------------------------------------------------

  local function item_info(tr, item, item_index)
    local info = obj({
      index = item_index,
      position = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
      length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
      vol_lin = reaper.GetMediaItemInfo_Value(item, "D_VOL"),
      vol_db = lin_to_db(reaper.GetMediaItemInfo_Value(item, "D_VOL")),
      fadein = reaper.GetMediaItemInfo_Value(item, "D_FADEINLEN"),
      fadeout = reaper.GetMediaItemInfo_Value(item, "D_FADEOUTLEN"),
      mute = reaper.GetMediaItemInfo_Value(item, "B_MUTE") ~= 0,
      selected = reaper.GetMediaItemInfo_Value(item, "B_UISEL") ~= 0,
      take_count = reaper.GetMediaItemNumTakes(item),
    })
    local take = reaper.GetActiveTake(item)
    if take then
      local _, take_name = reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", "", false)
      local source = reaper.GetMediaItemTake_Source(take)
      local filename = ""
      if source then filename = reaper.GetMediaSourceFileName(source, "") or "" end
      info.take_name = take_name or ""
      info.source = filename
      info.is_midi = reaper.TakeIsMIDI(take)
      info.take_vol_lin = reaper.GetMediaItemTakeInfo_Value(take, "D_VOL")
      info.take_vol_db = lin_to_db(info.take_vol_lin)
      info.take_pan = reaper.GetMediaItemTakeInfo_Value(take, "D_PAN")
      info.take_pitch = reaper.GetMediaItemTakeInfo_Value(take, "D_PITCH")
      info.take_playrate = reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
      info.take_start_offset = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
    end
    return info
  end

  ------------------------------------------------------------------------------
  -- Envelopes
  ------------------------------------------------------------------------------

  local function resolve_env(tr, args)
    if is_set(args, "fx") and is_set(args, "param") then
      local fx = resolve_fx(tr, args.fx)
      local p = resolve_param(tr, fx, args.param)
      local env = reaper.GetFXEnvelope(tr, fx, p, args.create and true or false)
      if not env then error("FX parameter envelope not found (pass create=true to create it)", 0) end
      return env, "fx"
    end
    if is_set(args, "env") then
      local sel = args.env
      if type(sel) == "number" then
        if sel ~= math.floor(sel) or sel < 0 or sel >= reaper.CountTrackEnvelopes(tr) then
          error("envelope index out of range: " .. tostring(sel), 0)
        end
        local env = reaper.GetTrackEnvelope(tr, sel)
        if not env then error("envelope not found at index " .. tostring(sel), 0) end
        return env, "track"
      elseif type(sel) == "string" then
        for i = 0, reaper.CountTrackEnvelopes(tr) - 1 do
          local env = reaper.GetTrackEnvelope(tr, i)
          local _, name = reaper.GetEnvelopeName(env, "")
          if name == sel then return env, "track" end
        end
        local env = reaper.GetTrackEnvelopeByChunkName(tr, sel)
        if env then return env, "track" end
        local ok, env2 = pcall(reaper.GetTrackEnvelopeByName, tr, sel)
        if ok and env2 then return env2, "track" end
        error("track envelope not found: " .. sel, 0)
      end
      error("args.env must be an index (0-based) or envelope name/chunk name", 0)
    end
    error("specify envelope with fx+param or env", 0)
  end

  local function env_info(env, index)
    local _, name = reaper.GetEnvelopeName(env, "")
    return obj({
      index = index,
      name = name,
      scaling_mode = reaper.GetEnvelopeScalingMode(env),
      point_count = reaper.CountEnvelopePoints(env),
    })
  end

  local function env_points(env, t0, t1)
    local pts = {}
    for i = 0, reaper.CountEnvelopePoints(env) - 1 do
      local retval, t, v, shape, tension, selected = reaper.GetEnvelopePoint(env, i)
      if retval then
        if (t0 == nil or t >= t0) and (t1 == nil or t <= t1) then
          pts[#pts + 1] = obj({ time = t, value = v, shape = shape, tension = tension, selected = selected })
        end
      end
    end
    return pts
  end

  local function env_payload(tr, env, args)
    local idx = nil
    for i = 0, reaper.CountTrackEnvelopes(tr) - 1 do
      if reaper.GetTrackEnvelope(tr, i) == env then idx = i; break end
    end
    local info = env_info(env, idx)
    info.points = env_points(env, is_set(args, "from") and num(args["from"], "from") or nil, is_set(args, "to") and num(args.to, "to") or nil)
    return info
  end

  ------------------------------------------------------------------------------
  -- Project / transport
  ------------------------------------------------------------------------------

  local function transport_state()
    local ps = reaper.GetPlayState()
    local state = "stopped"
    if has_bit(ps, 4) then state = "recording"
    elseif has_bit(ps, 2) then state = "paused"
    elseif has_bit(ps, 1) then state = "playing" end
    local ts0, ts1 = reaper.GetSet_LoopTimeRange2(PROJ, false, false, 0, 0, false)
    local l0, l1 = reaper.GetSet_LoopTimeRange2(PROJ, false, true, 0, 0, false)
    return obj({
      state = state,
      play_state = ps,
      playing = has_bit(ps, 1),
      paused = has_bit(ps, 2),
      recording = has_bit(ps, 4),
      cursor = reaper.GetCursorPosition(),
      play_position = reaper.GetPlayPosition(),
      ["repeat"] = reaper.GetSetRepeat(-1) ~= 0,
      playrate = reaper.Master_GetPlayRate(PROJ),
      time_sel_start = ts0,
      time_sel_end = ts1,
      loop_start = l0,
      loop_end = l1,
    })
  end

  local function project_info()
    local _, projfn = reaper.EnumProjects(-1, "")
    local dir = reaper.GetProjectPath("") or ""
    local sr = reaper.GetSetProjectInfo(PROJ, "PROJECT_SRATE", 0, false)
    local sr_use = reaper.GetSetProjectInfo(PROJ, "PROJECT_SRATE_USE", 0, false)
    local pos = reaper.GetCursorPosition()
    local ts_num, ts_den = reaper.TimeMap_GetTimeSigAtTime(PROJ, pos)
    local total_markers, n_markers, n_regions = reaper.CountProjectMarkers(PROJ)
    return obj({
      name = reaper.GetProjectName(PROJ, ""),
      path = projfn or "",
      directory = dir,
      length = reaper.GetProjectLength(PROJ),
      sample_rate = sr,
      sample_rate_use = sr_use,
      tempo = reaper.Master_GetTempo(),
      time_sig_num = ts_num,
      time_sig_den = ts_den,
      track_count = track_count(),
      marker_count = n_markers or 0,
      region_count = n_regions or 0,
      dirty = reaper.IsProjectDirty(PROJ) ~= 0,
      transport = transport_state(),
      reaper_version = reaper.GetAppVersion(),
    })
  end

  local function project_markers()
    local markers, regions = {}, {}
    local total = reaper.CountProjectMarkers(PROJ)
    for i = 0, total - 1 do
      local retval, isrgn, pos, rgnend, name, idxnum, color = reaper.EnumProjectMarkers3(PROJ, i)
      if retval and retval ~= 0 then
        local entry = obj({ index = i, number = idxnum, name = name, position = pos, color = color })
        if isrgn then
          entry["end"] = rgnend
          entry.length = rgnend - pos
          regions[#regions + 1] = entry
        else
          markers[#markers + 1] = entry
        end
      end
    end
    return obj({ markers = markers, regions = regions })
  end

  ------------------------------------------------------------------------------
  -- Commands: basic
  ------------------------------------------------------------------------------

  reg("ping", function()
    return obj({
      pong = true,
      bridge = "Karamush Mix Bridge",
      version = "0.1.0",
      time = os.time(),
      reaper_version = reaper.GetAppVersion(),
      project = project_info(),
    })
  end)

  reg("project.info", function()
    return project_info()
  end)

  reg("project.markers", function()
    return project_markers()
  end)

  reg("project.save_as", function(args)
    if type(args.path) ~= "string" or args.path == "" then error("args.path (string) required", 0) end
    -- options & 8: set as the new project filename for this ReaProject (clears dirty state on success).
    reaper.Main_SaveProjectEx(PROJ, args.path, 8)
    return obj({ saved = true, path = args.path, dirty = reaper.IsProjectDirty(PROJ) ~= 0 })
  end)

  reg("project.save_copy", function(args)
    if type(args.path) ~= "string" or args.path == "" then error("args.path (string) required", 0) end
    -- options 0: save a copy without changing the active project's filename.
    reaper.Main_SaveProjectEx(PROJ, args.path, 0)
    return obj({ saved_copy = true, path = args.path, dirty = reaper.IsProjectDirty(PROJ) ~= 0 })
  end)

  reg("transport.get", function()
    return transport_state()
  end)

  reg("transport.set", function(args)
    if is_set(args, "position") then
      reaper.SetEditCurPos(num(args.position, "position"), true, opt_bool(args, "seek_play", false))
    end
    if is_set(args, "repeat") then
      reaper.GetSetRepeat(bool_val(args["repeat"]) and 1 or 0)
    end
    if is_set(args, "time_sel") then
      local ts = args.time_sel
      if type(ts) ~= "table" then error("time_sel must be [start, end] or {start=, end=}", 0) end
      local a, b = ts[1] or ts.start, ts[2] or ts["end"]
      a, b = num(a, "time_sel.start"), num(b, "time_sel.end")
      if b < a then a, b = b, a end
      reaper.GetSet_LoopTimeRange2(PROJ, true, false, a, b, false)
    end
    if is_set(args, "loop") then
      local lp = args.loop
      if type(lp) ~= "table" then error("loop must be [start, end] or {start=, end=}", 0) end
      local a, b = lp[1] or lp.start, lp[2] or lp["end"]
      a, b = num(a, "loop.start"), num(b, "loop.end")
      if b < a then a, b = b, a end
      reaper.GetSet_LoopTimeRange2(PROJ, true, true, a, b, false)
    end
    if is_set(args, "action") then
      local act = args.action
      if act == "play" then reaper.Main_OnCommand(1007, 0)
      elseif act == "stop" then reaper.Main_OnCommand(1016, 0)
      elseif act == "pause" then reaper.Main_OnCommand(1008, 0)
      elseif act == "record" then reaper.Main_OnCommand(1013, 0)
      elseif act == "toggle_play" then
        if has_bit(reaper.GetPlayState(), 1) then reaper.Main_OnCommand(1016, 0) else reaper.Main_OnCommand(1007, 0) end
      elseif act == "go_start" then reaper.Main_OnCommand(40042, 0)
      elseif act == "go_end" then reaper.Main_OnCommand(40043, 0)
      else error("unknown transport action: " .. tostring(act), 0) end
    end
    return transport_state()
  end)

  ------------------------------------------------------------------------------
  -- Commands: tracks
  ------------------------------------------------------------------------------

  reg("tracks.list", function()
    local out = {}
    for i = 0, track_count() - 1 do
      out[#out + 1] = track_info(reaper.GetTrack(PROJ, i), i + 1)
    end
    return out
  end)

  reg("track.get", function(args)
    local tr, idx = resolve_track(args.track)
    local info = track_info(tr, idx)
    return info
  end, { refresh = false })

  local function do_track_set(tr, idx, args)
    local changed = {}
    if is_set(args, "name") then
      if type(args.name) ~= "string" then error("name must be a string", 0) end
      reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", args.name, true)
      changed[#changed + 1] = "name"
    end
    if is_set(args, "vol_lin") and is_set(args, "vol_db") then
      error("provide only one of vol_lin / vol_db", 0)
    end
    if is_set(args, "vol_lin") then
      local v = num(args.vol_lin, "vol_lin")
      if v < 0 then error("vol_lin must be >= 0", 0) end
      reaper.SetMediaTrackInfo_Value(tr, "D_VOL", v)
      changed[#changed + 1] = "vol"
    elseif is_set(args, "vol_db") then
      reaper.SetMediaTrackInfo_Value(tr, "D_VOL", db_to_lin(args.vol_db))
      changed[#changed + 1] = "vol"
    end
    if is_set(args, "pan") then
      local p = num(args.pan, "pan")
      if p < -1 then p = -1 elseif p > 1 then p = 1 end
      reaper.SetMediaTrackInfo_Value(tr, "D_PAN", p)
      changed[#changed + 1] = "pan"
    end
    if is_set(args, "mute") then
      reaper.SetMediaTrackInfo_Value(tr, "B_MUTE", bool_val(args.mute) and 1 or 0)
      changed[#changed + 1] = "mute"
    end
    if is_set(args, "solo") then
      local s = args.solo
      if type(s) == "boolean" then s = s and 1 or 0 end
      s = num(s, "solo")
      if s < 0 or s > 3 or s ~= math.floor(s) then error("solo must be 0..3 (or boolean)", 0) end
      reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", s)
      changed[#changed + 1] = "solo"
    end
    if is_set(args, "selected") then
      reaper.SetMediaTrackInfo_Value(tr, "I_SELECTED", bool_val(args.selected) and 1 or 0)
      changed[#changed + 1] = "selected"
    end
    if is_set(args, "recarm") then
      reaper.SetMediaTrackInfo_Value(tr, "I_RECARM", bool_val(args.recarm) and 1 or 0)
      changed[#changed + 1] = "recarm"
    end
    if is_set(args, "recmon") then
      reaper.SetMediaTrackInfo_Value(tr, "I_RECMON", opt_int(args, "recmon", 0))
      changed[#changed + 1] = "recmon"
    end
    if is_set(args, "color_rgb") then
      local c = args.color_rgb
      if type(c) ~= "table" or type(c[1]) ~= "number" or type(c[2]) ~= "number" or type(c[3]) ~= "number" then
        error("color_rgb must be [r, g, b] (0..255)", 0)
      end
      local r = math.max(0, math.min(255, math.floor(c[1])))
      local g = math.max(0, math.min(255, math.floor(c[2])))
      local b = math.max(0, math.min(255, math.floor(c[3])))
      reaper.SetTrackColor(tr, reaper.ColorToNative(r, g, b) + 0x1000000)
      changed[#changed + 1] = "color"
    end
    if is_set(args, "folder_depth") then
      if idx == 0 then error("folder_depth is not applicable to master", 0) end
      local fd = opt_int(args, "folder_depth", 0)
      reaper.SetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH", fd)
      changed[#changed + 1] = "folder_depth"
    end
    if is_set(args, "nchan") then
      if idx == 0 then error("nchan is not applicable to master", 0) end
      local n = opt_int(args, "nchan", 2)
      if n < 2 or n > 128 then error("nchan must be 2..128", 0) end
      reaper.SetMediaTrackInfo_Value(tr, "I_NCHAN", n)
      changed[#changed + 1] = "nchan"
    end
    return changed
  end

  reg("tracks.set", function(args)
    local tr, idx = resolve_track(args.track)
    local changed = do_track_set(tr, idx, args)
    local info = track_info(tr, idx)
    info.changed = changed
    return info
  end, { undo = "track edit", refresh = true })

  reg("tracks.add", function(args)
    local pos = opt_int(args, "position", nil) -- 1-based insertion position; nil = append
    local n = track_count()
    local insert_index = n
    if pos ~= nil then
      if pos < 1 or pos > n + 1 then error(string.format("position out of range 1..%d", n + 1), 0) end
      insert_index = pos - 1
    end
    reaper.InsertTrackAtIndex(insert_index, true)
    local tr = reaper.GetTrack(PROJ, insert_index)
    if not tr then error("failed to insert track", 0) end
    if is_set(args, "name") then
      reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", tostring(args.name), true)
    end
    local sub = {}
    for k, v in pairs(args) do
      if k ~= "position" and k ~= "name" then sub[k] = v end
    end
    do_track_set(tr, insert_index + 1, sub)
    return track_info(tr, insert_index + 1)
  end, { undo = "add track", refresh = true })

  ------------------------------------------------------------------------------
  -- Commands: FX
  ------------------------------------------------------------------------------

  reg("fx.list", function(args)
    local tr = resolve_track(args.track)
    local out = {}
    for fx = 0, fx_count(tr) - 1 do
      out[#out + 1] = fx_info(tr, fx)
    end
    return out
  end)

  reg("fx.params", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local out = {}
    for p = 0, reaper.TrackFX_GetNumParams(tr, fx) - 1 do
      out[#out + 1] = param_info(tr, fx, p)
    end
    return out
  end)

  reg("fx.param.set", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local p = resolve_param(tr, fx, args.param)
    return set_fx_param(tr, fx, p, args)
  end, { undo = "fx param", refresh = true })

  reg("fx.set_params", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local list = args.params
    if type(list) ~= "table" then error("args.params must be an array of {param=, value=} or {param=, normalized=}", 0) end
    local out = {}
    for i = 1, #list do
      local item = list[i]
      local p = resolve_param(tr, fx, item.param)
      out[#out + 1] = set_fx_param(tr, fx, p, item)
    end
    return out
  end, { undo = "fx params", refresh = true })

  reg("fx.add", function(args)
    local tr = resolve_track(args.track)
    if type(args.name) ~= "string" or args.name == "" then error("args.name (plugin name) required", 0) end
    local recfx = opt_bool(args, "recfx", false)
    local inst
    if is_set(args, "position") then
      local pos = opt_int(args, "position", 0)
      if pos < 0 then error("position must be >= 0", 0) end
      inst = -(1000 + pos)
    elseif opt_bool(args, "once", false) then
      inst = 1
    else
      inst = -1
    end
    local idx = reaper.TrackFX_AddByName(tr, args.name, recfx, inst)
    if idx < 0 then error("could not add FX: " .. args.name .. " (TrackFX_AddByName returned " .. tostring(idx) .. ")", 0) end
    if is_set(args, "preset_index") then
      reaper.TrackFX_SetPresetByIndex(tr, idx, opt_int(args, "preset_index", 0))
    elseif is_set(args, "preset") then
      reaper.TrackFX_SetPreset(tr, idx, tostring(args.preset))
    end
    return fx_info(tr, idx)
  end, { undo = "add fx", refresh = true })

  reg("fx.remove", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    reaper.TrackFX_Delete(tr, fx)
    return obj({ removed = fx, fx_count = fx_count(tr) })
  end, { undo = "remove fx", refresh = true })

  reg("fx.set_enabled", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local enabled
    if is_set(args, "enabled") then enabled = bool_val(args.enabled)
    elseif is_set(args, "bypassed") then enabled = not bool_val(args.bypassed)
    else error("provide args.enabled or args.bypassed", 0) end
    reaper.TrackFX_SetEnabled(tr, fx, enabled)
    return fx_info(tr, fx)
  end, { undo = "fx bypass", refresh = true })

  reg("fx.set_offline", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local offline = bool_val(args.offline, false)
    if not reaper.TrackFX_SetOffline then error("TrackFX_SetOffline is not available in this REAPER build", 0) end
    reaper.TrackFX_SetOffline(tr, fx, offline)
    return fx_info(tr, fx)
  end, { undo = "fx offline", refresh = true })

  reg("fx.set_preset", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local ok
    if is_set(args, "index") then
      ok = reaper.TrackFX_SetPresetByIndex(tr, fx, opt_int(args, "index", 0))
    elseif is_set(args, "name") then
      ok = reaper.TrackFX_SetPreset(tr, fx, tostring(args.name))
    else
      error("provide args.index or args.name", 0)
    end
    if not ok then error("failed to set preset", 0) end
    return fx_info(tr, fx)
  end, { undo = "fx preset", refresh = true })

  reg("fx.move", function(args)
    local src_tr = resolve_track(args.track)
    local fx = resolve_fx(src_tr, args.fx)
    local dst_tr = src_tr
    if is_set(args, "dest_track") then dst_tr = resolve_track(args.dest_track) end
    local dst_count = fx_count(dst_tr)
    local dst_idx
    if is_set(args, "dest_index") then
      dst_idx = opt_int(args, "dest_index", 0)
      if dst_idx < 0 or dst_idx > dst_count then error("dest_index out of range 0.." .. dst_count, 0) end
    else
      dst_idx = dst_count
    end
    -- When moving down within the same chain, account for the removed source slot.
    if src_tr == dst_tr and dst_idx > fx then dst_idx = dst_idx - 1 end
    if src_tr == dst_tr and dst_idx == fx then return fx_info(src_tr, fx) end
    reaper.TrackFX_CopyToTrack(src_tr, fx, dst_tr, dst_idx, true)
    local new_idx = dst_idx
    if src_tr == dst_tr and dst_idx > fx then new_idx = dst_idx end
    return obj({ track = args.track, fx = new_idx, dest_track = args.dest_track or args.track, fx_info = fx_info(dst_tr, new_idx) })
  end, { undo = "move fx", refresh = true })

  ------------------------------------------------------------------------------
  -- Commands: sends
  ------------------------------------------------------------------------------

  reg("sends.list", function(args)
    local tr = resolve_track(args.track)
    local out = {}
    local n = reaper.GetTrackNumSends(tr, 0)
    for idx = 0, n - 1 do out[#out + 1] = send_info(tr, idx) end
    return out
  end)

  reg("sends.add", function(args)
    local src = resolve_track(args.track)
    if is_set(args, "dest") then
      local dst = resolve_track(args.dest)
      if dst == src then error("cannot create a send from a track to itself", 0) end
      local idx = reaper.CreateTrackSend(src, dst)
      if idx == nil or idx < 0 then error("CreateTrackSend failed", 0) end
      set_send_fields(src, idx, args)
      return send_info(src, idx)
    elseif is_set(args, "dest_guid") then
      local dst = resolve_track(args.dest_guid)
      if dst == src then error("cannot create a send from a track to itself", 0) end
      local idx = reaper.CreateTrackSend(src, dst)
      if idx == nil or idx < 0 then error("CreateTrackSend failed", 0) end
      set_send_fields(src, idx, args)
      return send_info(src, idx)
    end
    error("args.dest (track selector) required", 0)
  end, { undo = "add send", refresh = true })

  reg("sends.set", function(args)
    local tr = resolve_track(args.track)
    local idx = opt_int(args, "index", nil)
    if idx == nil then error("args.index (0-based send index) required", 0) end
    local n = reaper.GetTrackNumSends(tr, 0)
    if idx < 0 or idx >= n then error(string.format("send index out of range: %d (sends: 0..%d)", idx, n - 1), 0) end
    set_send_fields(tr, idx, args)
    return send_info(tr, idx)
  end, { undo = "edit send", refresh = true })

  reg("sends.remove", function(args)
    local tr = resolve_track(args.track)
    local idx = opt_int(args, "index", nil)
    if idx == nil then error("args.index (0-based send index) required", 0) end
    local n = reaper.GetTrackNumSends(tr, 0)
    if idx < 0 or idx >= n then error(string.format("send index out of range: %d (sends: 0..%d)", idx, n - 1), 0) end
    local ok = reaper.RemoveTrackSend(tr, 0, idx)
    if not ok then error("RemoveTrackSend failed", 0) end
    return obj({ removed = idx, sends_left = reaper.GetTrackNumSends(tr, 0) })
  end, { undo = "remove send", refresh = true })

  ------------------------------------------------------------------------------
  -- Commands: items
  ------------------------------------------------------------------------------

  reg("items.list", function(args)
    local tr = resolve_track(args.track)
    local out = {}
    for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
      out[#out + 1] = item_info(tr, reaper.GetTrackMediaItem(tr, i), i)
    end
    return out
  end)

  reg("items.add", function(args)
    local tr, tr_idx = resolve_track(args.track)
    if tr_idx == 0 then error("cannot add media items to the master track", 0) end
    if type(args.file) ~= "string" or args.file == "" then error("args.file (path to audio file) required", 0) end
    local source = reaper.PCM_Source_CreateFromFile(args.file)
    if not source then error("cannot open media file: " .. args.file, 0) end
    local position = opt_num(args, "position", 0)
    if position < 0 then error("position must be >= 0", 0) end
    local item = reaper.AddMediaItemToTrack(tr)
    if not item then error("AddMediaItemToTrack failed", 0) end
    local take = reaper.AddTakeToMediaItem(item)
    if not take then error("AddTakeToMediaItem failed", 0) end
    reaper.SetMediaItemTake_Source(take, source)
    reaper.SetMediaItemInfo_Value(item, "D_POSITION", position)
    local src_len, is_qn = reaper.GetMediaSourceLength(source)
    local length = opt_num(args, "length", src_len)
    if length <= 0 then error("could not determine media length; pass args.length", 0) end
    reaper.SetMediaItemInfo_Value(item, "D_LENGTH", length)
    if is_set(args, "name") then
      reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", tostring(args.name), true)
    end
    reaper.UpdateItemInProject(item)
    local new_index = 0
    for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
      if reaper.GetTrackMediaItem(tr, i) == item then new_index = i; break end
    end
    return item_info(tr, item, new_index)
  end, { undo = "add item", refresh = true })

  local function resolve_item(tr, sel)
    local n = reaper.CountTrackMediaItems(tr)
    if type(sel) ~= "number" or sel ~= math.floor(sel) or sel < 0 or sel >= n then
      error(string.format("item index out of range: %s (items: 0..%d)", tostring(sel), n - 1), 0)
    end
    return reaper.GetTrackMediaItem(tr, sel)
  end

  reg("items.set", function(args)
    local tr = resolve_track(args.track)
    local idx = opt_int(args, "item", nil)
    if idx == nil then error("args.item (0-based item index) required", 0) end
    local item = resolve_item(tr, idx)
    if is_set(args, "vol_lin") and is_set(args, "vol_db") then error("provide only one of vol_lin / vol_db", 0) end
    if is_set(args, "vol_lin") then
      local v = num(args.vol_lin, "vol_lin")
      if v < 0 then error("vol_lin must be >= 0", 0) end
      reaper.SetMediaItemInfo_Value(item, "D_VOL", v)
    elseif is_set(args, "vol_db") then
      reaper.SetMediaItemInfo_Value(item, "D_VOL", db_to_lin(args.vol_db))
    end
    if is_set(args, "mute") then reaper.SetMediaItemInfo_Value(item, "B_MUTE", bool_val(args.mute) and 1 or 0) end
    if is_set(args, "fadein") then
      local v = num(args.fadein, "fadein")
      if v < 0 then error("fadein must be >= 0", 0) end
      reaper.SetMediaItemInfo_Value(item, "D_FADEINLEN", v)
    end
    if is_set(args, "fadeout") then
      local v = num(args.fadeout, "fadeout")
      if v < 0 then error("fadeout must be >= 0", 0) end
      reaper.SetMediaItemInfo_Value(item, "D_FADEOUTLEN", v)
    end
    local take = reaper.GetActiveTake(item)
    if take and (is_set(args, "take_vol_lin") or is_set(args, "take_vol_db")) then
      local v
      if is_set(args, "take_vol_lin") then v = num(args.take_vol_lin, "take_vol_lin")
      else v = db_to_lin(args.take_vol_db) end
      reaper.SetMediaItemTakeInfo_Value(take, "D_VOL", v)
    end
    return item_info(tr, item, idx)
  end, { undo = "edit item", refresh = true })

  ------------------------------------------------------------------------------
  -- Commands: envelopes
  ------------------------------------------------------------------------------

  reg("env.list", function(args)
    local tr = resolve_track(args.track)
    local out = {}
    for i = 0, reaper.CountTrackEnvelopes(tr) - 1 do
      local env = reaper.GetTrackEnvelope(tr, i)
      out[#out + 1] = env_info(env, i)
    end
    return out
  end)

  reg("env.get", function(args)
    local tr = resolve_track(args.track)
    local env = resolve_env(tr, args)
    return env_payload(tr, env, args)
  end)

  reg("env.create_fx", function(args)
    local tr = resolve_track(args.track)
    local fx = resolve_fx(tr, args.fx)
    local p = resolve_param(tr, fx, args.param)
    local env = reaper.GetFXEnvelope(tr, fx, p, true)
    if not env then error("could not create FX parameter envelope", 0) end
    local info = obj({ created = true, name = select(2, reaper.GetEnvelopeName(env, "")), point_count = reaper.CountEnvelopePoints(env) })
    return info
  end, { undo = "create fx envelope", refresh = true })

  reg("env.add_points", function(args)
    local tr = resolve_track(args.track)
    local env = resolve_env(tr, args)
    local pts = args.points
    if type(pts) ~= "table" then error("args.points must be an array of {time=, value=, shape=, tension=}", 0) end
    if opt_bool(args, "clear", false) then
      reaper.DeleteEnvelopePointRange(env, -1e15, 1e15)
    end
    for i = 1, #pts do
      local pt = pts[i]
      local t = num(pt.time, "points.time")
      local v = num(pt.value, "points.value")
      local shape = opt_int(pt, "shape", 0)
      local tension = opt_num(pt, "tension", 0)
      if shape < 0 or shape > 5 then error("point shape must be 0..5", 0) end
      reaper.InsertEnvelopePoint(env, t, v, shape, tension, false, true)
    end
    reaper.Envelope_SortPoints(env)
    return env_payload(tr, env, args)
  end, { undo = "edit envelope", refresh = true })

  reg("env.clear", function(args)
    local tr = resolve_track(args.track)
    local env = resolve_env(tr, args)
    reaper.DeleteEnvelopePointRange(env, -1e15, 1e15)
    reaper.Envelope_SortPoints(env)
    return env_payload(tr, env, args)
  end, { undo = "clear envelope", refresh = true })

  reg("env.set_active", function(args)
    local tr = resolve_track(args.track)
    local env = resolve_env(tr, args)
    local active = bool_val(args.active, true)
    reaper.GetSetEnvelopeInfo_String(env, "ACTIVE", active and "1" or "0", true)
    return obj({ active = active })
  end, { undo = "toggle envelope", refresh = true })

  ------------------------------------------------------------------------------
  -- Commands: render / actions
  ------------------------------------------------------------------------------

  local function get_proj_str(key)
    local _, v = reaper.GetSetProjectInfo_String(PROJ, key, "", false)
    return v
  end

  local function set_proj_str(key, value)
    local ok = reaper.GetSetProjectInfo_String(PROJ, key, value, true)
    if not ok then error("GetSetProjectInfo_String failed for " .. key, 0) end
  end

  local RENDER_BOUNDS = {
    custom = 0, project = 1, time_selection = 2, regions = 3, all_regions = 3,
    selected_items = 4, selected_regions = 5, markers = 6, selected_markers = 7,
  }
  local RENDER_TAIL_BIT = { [0] = 1, [1] = 2, [2] = 4, [3] = 8, [5] = 8, [4] = 16, [6] = 8, [7] = 32 }

  local function render_settings()
    local function g(k) return reaper.GetSetProjectInfo(PROJ, k, 0, false) end
    return obj({
      settings = g("RENDER_SETTINGS"),
      bounds = g("RENDER_BOUNDSFLAG"),
      sample_rate = g("RENDER_SRATE"),
      channels = g("RENDER_CHANNELS"),
      start = g("RENDER_STARTPOS"),
      finish = g("RENDER_ENDPOS"),
      tail_flag = g("RENDER_TAILFLAG"),
      tail_ms = g("RENDER_TAILMS"),
      add_to_project = g("RENDER_ADDTOPROJ"),
      normalize = g("RENDER_NORMALIZE"),
      dither = g("RENDER_DITHER"),
      directory = get_proj_str("RENDER_FILE"),
      pattern = get_proj_str("RENDER_PATTERN"),
      format = get_proj_str("RENDER_FORMAT"),
      targets = get_proj_str("RENDER_TARGETS"),
      -- NOTE: RENDER_STATS / RENDER_STATS_SUMMARY are read-only render-result fields.
      -- Reading them with an empty string kills the ReaScript context in REAPER 7.83,
      -- so they are intentionally not queried here.
    })
  end

  reg("render.get_settings", function()
    return render_settings()
  end)

  reg("render.configure", function(args)
    local function set_num(key, value)
      reaper.GetSetProjectInfo(PROJ, key, num(value, key), true)
    end
    if is_set(args, "settings") then set_num("RENDER_SETTINGS", args.settings) end
    if is_set(args, "bounds") then
      local b = args.bounds
      if type(b) == "string" then
        b = RENDER_BOUNDS[b:lower()]
        if b == nil then error("unknown bounds: " .. tostring(args.bounds), 0) end
      end
      b = num(b, "bounds")
      reaper.GetSetProjectInfo(PROJ, "RENDER_BOUNDSFLAG", b, true)
    end
    if is_set(args, "start") then set_num("RENDER_STARTPOS", args.start) end
    if is_set(args, "finish") then set_num("RENDER_ENDPOS", args.finish) end
    if is_set(args, "sample_rate") then set_num("RENDER_SRATE", args.sample_rate) end
    if is_set(args, "channels") then set_num("RENDER_CHANNELS", args.channels) end
    if is_set(args, "tail_ms") then
      set_num("RENDER_TAILMS", args.tail_ms)
      if not is_set(args, "tail_flag") then
        local b = reaper.GetSetProjectInfo(PROJ, "RENDER_BOUNDSFLAG", 0, false)
        local bitv = RENDER_TAIL_BIT[b]
        if bitv then reaper.GetSetProjectInfo(PROJ, "RENDER_TAILFLAG", bitv, true) end
      end
    end
    if is_set(args, "tail_flag") then set_num("RENDER_TAILFLAG", args.tail_flag) end
    if is_set(args, "add_to_project") then set_num("RENDER_ADDTOPROJ", args.add_to_project) end
    if is_set(args, "normalize") then set_num("RENDER_NORMALIZE", args.normalize) end
    if is_set(args, "dither") then set_num("RENDER_DITHER", args.dither) end
    if is_set(args, "directory") then set_proj_str("RENDER_FILE", tostring(args.directory)) end
    if is_set(args, "pattern") then set_proj_str("RENDER_PATTERN", tostring(args.pattern)) end
    if is_set(args, "format") then set_proj_str("RENDER_FORMAT", tostring(args.format)) end
    return render_settings()
  end, { refresh = false })

  reg("render.start", function()
    -- 42230: File: Render project, using the most recent render settings, auto-close render dialog.
    -- (41824 is the same without auto-closing the render dialog.)
    local before = get_proj_str("RENDER_TARGETS")
    reaper.Main_OnCommand(42230, 0)
    return obj({ triggered = true, action = 42230, targets = before })
  end, { refresh = false })

  reg("action.run", function(args)
    local id = args.id
    if type(id) == "string" then
      local resolved = reaper.NamedCommandLookup(id)
      if resolved == 0 then
        resolved = tonumber(id)
        if not resolved then error("unknown action: " .. id, 0) end
      end
      id = resolved
    end
    id = num(id, "id")
    reaper.Main_OnCommand(id, opt_int(args, "flag", 0))
    return obj({ executed = id })
  end)

  ------------------------------------------------------------------------------
  -- Service commands
  ------------------------------------------------------------------------------

  reg("shutdown", function()
    commands._shutdown = true
    return obj({ stopping = true })
  end)

  return commands
end
