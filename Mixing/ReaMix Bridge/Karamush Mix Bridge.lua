-- @noindex
--[[
  Karamush Mix Bridge
  ===================
  REAPER ReaScript side of ReaMixingBridge.

  Communication is a filesystem JSON queue (no sockets needed, REAPER's Lua has none):
    Python -> ipc/queue/<id>.json       command  {"id": "...", "cmd": "tracks.list", "args": {...}}
    Lua    -> ipc/responses/<id>.json   response {"id": "...", "ok": true, "result": ...}
  The script runs inside REAPER and polls ipc/queue from a reaper.defer() loop.

  Registered as action "Custom: Karamush Mix Bridge.lua" by install/startup.lua,
  which is called from REAPER's Scripts/__startup.lua on every launch.

  Paths are resolved relative to this file, so the project folder can be moved;
  only the startup hook and the action registration need updating then.
]]

local INFO = debug.getinfo(1, "S")
local SOURCE = INFO.source:gsub("^@", "")
local ROOT = SOURCE:match("^(.*)[\\/][^\\/]+$") or "."
ROOT = ROOT:gsub("\\", "/")

local IPC = ROOT .. "/ipc"
local QUEUE = IPC .. "/queue"
local RESPONSES = IPC .. "/responses"
local TMP = IPC .. "/tmp"
local LOGS = IPC .. "/logs"
local LOGFILE = LOGS .. "/bridge.log"
local HEARTBEAT = IPC .. "/bridge.alive"

local POLL_INTERVAL = 0.04
local HEARTBEAT_INTERVAL = 1.0
local MAX_PER_TICK = 64
local HEARTBEAT_STALE_SECONDS = 4
local VERSION = "0.1.0"

local function ensure_dir(path)
  reaper.RecursiveCreateDirectory(path, 0)
end

ensure_dir(IPC)
ensure_dir(QUEUE)
ensure_dir(RESPONSES)
ensure_dir(TMP)
ensure_dir(LOGS)

local function log(level, msg)
  local f = io.open(LOGFILE, "a")
  if f then
    f:write(os.date("%Y-%m-%d %H:%M:%S"), " [", level, "] ", tostring(msg), "\n")
    f:close()
  end
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local data = f:read("*a")
  f:close()
  return data
end

local function write_file(path, data)
  local f, err = io.open(path, "wb")
  if not f then return false, err end
  local ok, werr = f:write(data)
  f:close()
  if not ok then return false, werr end
  return true
end

local function write_atomic(target, tmp_path, data)
  local ok, err = write_file(tmp_path, data)
  if not ok then return false, err end
  os.remove(target)
  local ok2, err2 = os.rename(tmp_path, target)
  if not ok2 then
    os.remove(tmp_path)
    return false, err2
  end
  return true
end

local function read_heartbeat()
  local data = read_file(HEARTBEAT)
  if not data then return nil end
  return tonumber(data:match("^(%d+)"))
end

local function write_heartbeat(now)
  -- Heartbeat content is an epoch timestamp; the file mtime is also checked by Python.
  local f = io.open(HEARTBEAT, "w")
  if f then
    f:write(tostring(now))
    f:close()
  end
end

-- Single instance guard: a fresh heartbeat means another copy is already polling.
local now = os.time()
local hb = read_heartbeat()
if hb and now - hb < HEARTBEAT_STALE_SECONDS then
  log("INFO", string.format("second instance refused (heartbeat %ds old)", now - hb))
  return
end

-- Load modules. Any failure is logged; REAPER also shows script errors in its console/dialog.
local ok_json, json = pcall(dofile, ROOT .. "/lua/json.lua")
if not ok_json then
  log("ERROR", "failed to load lua/json.lua: " .. tostring(json))
  error("Karamush Mix Bridge: failed to load lua/json.lua: " .. tostring(json))
end

local ok_handlers, handlers_factory = pcall(dofile, ROOT .. "/lua/handlers.lua")
if not ok_handlers then
  log("ERROR", "failed to load lua/handlers.lua: " .. tostring(handlers_factory))
  error("Karamush Mix Bridge: failed to load lua/handlers.lua: " .. tostring(handlers_factory))
end

local ok_build, commands = pcall(handlers_factory, { json = json, log = log })
if not ok_build then
  log("ERROR", "failed to initialise handlers: " .. tostring(commands))
  error("Karamush Mix Bridge: failed to initialise handlers: " .. tostring(commands))
end

local running = true
local next_poll = 0
local next_heartbeat = 0

-- Keep the log bounded: rotate at 2 MB at bridge start.
do
  local lf = io.open(LOGFILE, "rb")
  if lf then
    local size = lf:seek("end")
    lf:close()
    if size and size > 2 * 1024 * 1024 then
      os.remove(LOGFILE .. ".1")
      os.rename(LOGFILE, LOGFILE .. ".1")
    end
  end
end

write_heartbeat(now)
log("INFO", string.format("bridge started (version %s, root %s, reaper %s)", VERSION, ROOT, reaper.GetAppVersion()))

if reaper.atexit then
  pcall(reaper.atexit, function()
    local b = read_heartbeat()
    if b and os.time() - b < HEARTBEAT_STALE_SECONDS then os.remove(HEARTBEAT) end
    log("INFO", "REAPER atexit: bridge stopped")
  end)
end

-- reaper.EnumerateFiles can keep returning names of already-deleted files from
-- its directory cache, so remember every name we have already seen. Request ids
-- are unique, therefore a known name never needs to be processed again.
local known_queue_files = {}

local function list_queue()
  local files = {}
  local i = 0
  while true do
    local name = reaper.EnumerateFiles(QUEUE, i)
    if not name then break end
    if name:match("%.json$") and not name:match("^%.") and not known_queue_files[name] then
      files[#files + 1] = name
    end
    i = i + 1
  end
  table.sort(files)
  return files
end

local function send_response(id, response)
  local target = RESPONSES .. "/" .. id .. ".json"
  local tmp = TMP .. "/resp_" .. id .. ".json.tmp"
  local ok, err = write_atomic(target, tmp, json.encode(response))
  if not ok then
    log("ERROR", "failed to write response for " .. id .. ": " .. tostring(err))
  end
  return ok
end

local function process_file(filename)
  known_queue_files[filename] = true
  local path = QUEUE .. "/" .. filename
  local text, rerr = read_file(path)
  if not text then
    log("ERROR", "cannot read " .. path .. ": " .. tostring(rerr))
    return
  end
  os.remove(path)

  local ok_dec, req = pcall(json.decode, text)
  if not ok_dec then
    log("ERROR", "bad JSON in " .. filename .. ": " .. tostring(req))
    return
  end
  if type(req) ~= "table" then
    log("ERROR", "request is not an object in " .. filename)
    return
  end
  local id = tostring(req.id or "")
  if not id:match("^[%w%._%-]+$") then
    log("ERROR", "invalid request id in " .. filename .. ": " .. id)
    return
  end
  local cmd = req.cmd
  if type(cmd) ~= "string" or cmd == "" then
    send_response(id, json.object({ id = id, ok = false, error = "request is missing string field 'cmd'" }))
    return
  end
  local args = req.args
  if args == nil or args == json.null then args = {} end
  if type(args) ~= "table" then
    send_response(id, json.object({ id = id, ok = false, error = "request field 'args' must be an object" }))
    return
  end

  local spec = commands[cmd]
  if not spec then
    send_response(id, json.object({ id = id, ok = false, error = "unknown command: " .. cmd }))
    log("WARN", "unknown command " .. cmd .. " (" .. id .. ")")
    return
  end

  log("INFO", string.format("cmd %s id=%s", cmd, id))
  local t0 = reaper.time_precise()
  local undo_desc = spec.undo
  if undo_desc then reaper.Undo_BeginBlock2(0) end

  local ok_run, result = xpcall(function()
    return spec.fn(args)
  end, function(err)
    return tostring(err) .. "\n" .. debug.traceback("", 2)
  end)

  if undo_desc then
    local desc = "ReaMix: " .. cmd
    if type(undo_desc) == "string" and undo_desc ~= "" then desc = "ReaMix: " .. undo_desc end
    reaper.Undo_EndBlock2(0, desc, -1)
  end

  local elapsed_ms = (reaper.time_precise() - t0) * 1000
  if ok_run then
    if spec.refresh or undo_desc then
      reaper.UpdateArrange()
      if reaper.TrackList_AdjustWindows then reaper.TrackList_AdjustWindows(false) end
    end
    if result == nil then result = json.null end
    send_response(id, json.object({ id = id, ok = true, result = result, elapsed_ms = elapsed_ms }))
  else
    local err = tostring(result)
    log("ERROR", "cmd " .. cmd .. " failed: " .. err)
    send_response(id, json.object({ id = id, ok = false, error = err, elapsed_ms = elapsed_ms }))
  end

  if commands._shutdown then
    running = false
    log("INFO", "shutdown requested by " .. id)
  end
end

local function loop()
  if not running then return end
  local t = reaper.time_precise()

  if t >= next_heartbeat then
    write_heartbeat(os.time())
    next_heartbeat = t + HEARTBEAT_INTERVAL
  end

  if t >= next_poll then
    next_poll = t + POLL_INTERVAL
    local ok_list, files = pcall(list_queue)
    if ok_list then
      local n = math.min(#files, MAX_PER_TICK)
      for i = 1, n do
        if not running then break end
        local ok_proc, perr = pcall(process_file, files[i])
        if not ok_proc then
          log("ERROR", "unhandled error while processing " .. tostring(files[i]) .. ": " .. tostring(perr))
        end
      end
    else
      log("ERROR", "list_queue failed: " .. tostring(files))
    end
  end

  if running then
    reaper.defer(loop)
  else
    os.remove(HEARTBEAT)
    log("INFO", "bridge stopped")
  end
end

reaper.defer(loop)
