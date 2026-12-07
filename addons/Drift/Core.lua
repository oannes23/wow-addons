-- Drift · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT). SPEC.md.
-- Unlock and drag Blizzard's windows and bags; their positions stick. Nothing Drift reads is secret.
local addonName, ns = ...
local L = ns.L

local pairs, type, print, format, sort, tconcat = pairs, type, print, string.format, table.sort, table.concat

local DEFAULTS = { version = 1, locked = true }

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

function ns.Say(msg) print(Stamp() .. "|cff66ccffDrift|r " .. msg) end

local function InitDB()
  DriftDB = type(DriftDB) == "table" and DriftDB or {}
  local db = DriftDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  db.pos = type(db.pos) == "table" and db.pos or {}
  ns.db = db
end

-- The one path for /drift and the Orrery menu (repo ADR 0003). `target` (reset only): one window, else all.
function ns.Command(cmd, target)
  local db, F = ns.db, ns.Frames
  if cmd == "unlock" or cmd == "lock" then
    db.locked = cmd == "lock"
    F.Scan()
    F.UpdateStrips()
    ns.Say(db.locked and L["Locked: windows stay where they are."]
      or L["Unlocked: drag the teal strip above any open window (or under the bags). /drift lock when done."])
  elseif cmd == "reset" then
    if target then
      if target == F.BAGS then db.bags = nil else db.pos[target] = nil end
      ns.Say(format(L["%s back to Blizzard's place (from the next time it opens)."], target == F.BAGS and L["Bags"] or target))
    else
      db.pos, db.bags = {}, nil
      ns.Say(L["All windows back to Blizzard's places (from the next time they open)."])
    end
  elseif cmd == "list" then
    local names = {}
    for name in pairs(db.pos) do names[#names + 1] = name end
    sort(names)
    if db.bags then names[#names + 1] = L["Bags"] end
    ns.Say(#names > 0 and format(L["Moved: %s"], tconcat(names, ", ")) or L["No windows moved yet."])
  else
    ns.Say(format(L["%s · /drift unlock|lock · reset · list"], db.locked and L["locked"] or L["unlocked"]))
  end
end

local function OrreryOptions()
  return {
    { type = "toggle", label = L["Unlocked (drag strips)"], get = function() return not ns.db.locked end,
      set = function(v) ns.Command(v and "unlock" or "lock") end },
    { type = "action", label = L["List moved windows"], run = function() ns.Command("list") end },
    { type = "action", label = L["Reset all positions"], run = function() ns.Command("reset") end },
  }
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, e)
  if e == "PLAYER_REGEN_ENABLED" then ns.Frames.Regen() else ns.Frames.Scan() end
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Frames.Init()
  events:RegisterEvent("ADDON_LOADED") -- load-on-demand panels (auction house, trainer, ...) join when they load
  events:RegisterEvent("PLAYER_REGEN_ENABLED")
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() ns.Command("") end })
end)

SLASH_DRIFT1 = "/drift"
SlashCmdList.DRIFT = function(msg)
  if not ns.db then return end
  ns.Command((msg or ""):lower():match("^%s*(%S*)"))
end

function Drift_OnCompartmentClick()
  ns.Command("")
end
