-- @noindex
-- Prints the ReaMix Bridge IPC folder path and a ready-to-use Python snippet.

local src = debug.getinfo(1, "S").source:gsub("^@", "")
local root = src:match("^(.*)[\\/][^\\/]+$") or "."
root = root:gsub("\\", "/")
local ipc = root .. "/ipc"

local hb = io.open(ipc .. "/bridge.alive", "r")
local alive = hb ~= nil
if hb then hb:close() end

local function out(s)
  reaper.ShowConsoleMsg(s .. "\n")
end

out("ReaMix Bridge — IPC path")
out("")
out("IPC folder : " .. ipc)
out("Bridge root: " .. root)
out("Heartbeat  : " .. (alive and "found" or "not found — run 'Karamush Mix Bridge.lua' and keep it running"))
out("")
out("Save this path for reamix (recommended):")
out("  reamix config set-ipc \"" .. ipc .. "\"")
out("")
out("Python (reamix):")
out("  from reamix import Bridge")
out("  b = Bridge(ipc_dir=r\"" .. ipc .. "\")")
out("")
out("Or set environment variable before starting Python:")
out("  REAMIX_ROOT=" .. root)
out("  # or: REAMIX_IPC_DIR=" .. ipc)
