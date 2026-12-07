-- Sync (SPEC D-091, ADR 0005 section 4): the pipeline's watcher imports WuweiDB on every /reload, so after a session that
-- added ledger rows (or recorded a Suggested decision) the player needs one reload. Pending() says so; Run() does it.
-- Never automatic. ReloadUI has no protection flag in the Forever docs (SPEC D-091); WuweiDB.syncReload = false makes the
-- button print the "type /reload" hint instead, for the day an insecure click is blocked.
local _, ns = ...
local L = ns.L

local type, pcall = type, pcall

local Sync = {}
ns.Sync = Sync

local base = { rows = 0, decisions = 0 }

local function Rows() return ns.Ledger and ns.Ledger.added or 0 end
local function Decisions() return ns.Proposals and ns.Proposals.recorded or 0 end

-- Baselines at addon load: a /reload (the sync itself) starts them again.
function Sync.Init()
  base.rows, base.decisions = Rows(), Decisions()
end

function Sync.Pending()
  if ns.Role and not ns.Role.Trading() then return false end
  return Rows() > base.rows or Decisions() > base.decisions
end

function Sync.Reloads() return not (ns.db and ns.db.syncReload == false) and type(ReloadUI) == "function" end

-- true when the UI reload was requested, false when the hint was printed instead.
function Sync.Run()
  if not Sync.Reloads() then
    print(ns.Stamp() .. "|cff00ccffWuwei|r " .. L["Sync: type /reload"])
    return false
  end
  pcall(ReloadUI)
  return true
end

-- /wuwei sync [on|off]: no argument = click; on/off sets whether the button reloads (off = the hint).
function Sync.Slash(rest)
  local a = (rest or ""):lower():match("^%s*(%S*)")
  if a == "on" then ns.db.syncReload = nil return L["sync: the button reloads the UI"]
  elseif a == "off" then ns.db.syncReload = false return L["sync: the button prints the /reload hint"] end
  if not Sync.Pending() then return L["sync: nothing new to import (no new ledger rows or decisions)"] end
  Sync.Run()
  return nil
end
