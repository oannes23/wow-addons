-- Orrery · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT). SPEC.md, repo ADR 0003.
-- One minimap-rim button and menu for all our addons' settings. Nothing Orrery reads is secret (SPEC viability table).
local addonName, ns = ...
local L = ns.L

local pairs, type, print = pairs, type, print

local DEFAULTS = {
  version = 1,
  angle = 200,
  locked = false,
  hidden = false,
}

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

function ns.Say(msg) print(Stamp() .. "|cff66ccffOrrery|r " .. msg) end

local function InitDB()
  OrreryDB = type(OrreryDB) == "table" and OrreryDB or {}
  local db = OrreryDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  ns.db = db
end

local function Command(cmd)
  local db = ns.db
  if cmd == "show" or cmd == "hide" then
    db.hidden = cmd == "hide"
    ns.Button.Update()
    ns.Say(db.hidden and L["Button hidden: /orrery show brings it back. The addon compartment and /orrery still open the menu."]
      or L["Button shown."])
  elseif cmd == "lock" or cmd == "unlock" then
    db.locked = cmd == "lock"
    ns.Say(db.locked and L["Button locked."] or L["Button unlocked: drag it along the minimap rim."])
  elseif cmd == "reset" then
    db.angle = ns.Button.DEFAULT_ANGLE
    ns.Button.Update()
    ns.Say(L["Button moved back to its default place."])
  else
    return false
  end
  return true
end

-- Orrery's own rows at the bottom of the menu, declared like any other addon's (ADR 0003).
function ns.OwnOptions()
  return {
    { type = "toggle", label = L["Lock button"], get = function() return ns.db.locked end,
      set = function(v) Command(v and "lock" or "unlock") end },
    { type = "action", label = L["Hide button"], run = function() Command("hide") end,
      tip = L["/orrery show brings it back."] },
  }
end

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Button.Update()
end)

SLASH_ORRERY1 = "/orrery"
SlashCmdList.ORRERY = function(msg)
  if not ns.db then return end
  local cmd = (msg or ""):lower():match("^%s*(%S*)")
  if cmd == "" then return ns.Menu.Open(nil) end
  if not Command(cmd) then ns.Say(L["/orrery opens the menu · show|hide · lock|unlock · reset"]) end
end

function Orrery_OnCompartmentClick()
  ns.Menu.Open(nil)
end
