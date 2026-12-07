-- Augur · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT). SPEC.md, repo ADR 0004.
-- Tooltips at the cursor; a glance by default, Shift for detail, Alt for IDs; other addons' rows in one place.
local addonName, ns = ...
local L = ns.L

local pairs, type, print, format, tconcat = pairs, type, print, string.format, table.concat

local DEFAULTS = { version = 1, anchor = "all", hint = true, live = true }
local ANCHORS = { all = true, world = true, off = true }

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

function ns.Say(msg) print(Stamp() .. "|cffb48cffAugur|r " .. msg) end

local function InitDB()
  AugurDB = type(AugurDB) == "table" and AugurDB or {}
  local db = AugurDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  if not ANCHORS[db.anchor] then db.anchor = DEFAULTS.anchor end
  ns.db = db
end

local ANCHOR_LABEL = { all = L["everywhere"], world = L["world units only"], off = L["off (Blizzard's place)"] }
local function OnOff(v) return v and L["on"] or L["off"] end

-- The one path for /augur and the Orrery menu (repo ADR 0003).
function ns.Command(cmd, arg)
  local db = ns.db
  if cmd == "anchor" and ANCHORS[arg] then
    db.anchor = arg
    ns.Say(format(L["Follow cursor: %s."], ANCHOR_LABEL[arg]))
  elseif (cmd == "hint" or cmd == "live") and (arg == "on" or arg == "off") then
    db[cmd] = arg == "on"
    ns.Say(format(cmd == "hint" and L["Hint line: %s."] or L["Live Shift/Alt while hovering: %s."], OnOff(db[cmd])))
  else
    local p = ns.Providers.Summary()
    ns.Say(format(L["Follow cursor: %s · hint %s · live %s · rows from: %s"], ANCHOR_LABEL[db.anchor], OnOff(db.hint),
      OnOff(db.live), #p > 0 and tconcat(p, ", ") or L["Augur only"]))
    ns.Say(L["/augur anchor all|world|off · hint on|off · live on|off. Hold Shift for more, Alt for IDs."])
  end
end

local function OrreryOptions()
  return {
    { type = "choice", label = L["Follow cursor"],
      values = { { "all", L["Everywhere"] }, { "world", L["World units only"] }, { "off", L["Off"] } },
      get = function() return ns.db.anchor end, set = function(v) ns.Command("anchor", v) end },
    { type = "toggle", label = L["Hint line when rows are hidden"], get = function() return ns.db.hint end,
      set = function(v) ns.Command("hint", v and "on" or "off") end },
    { type = "toggle", label = L["Live Shift/Alt while hovering"], get = function() return ns.db.live end,
      set = function(v) ns.Command("live", v and "on" or "off") end,
      tip = L["Rebuilds the tooltip when you press Shift or Alt. Out of combat only."] },
    { type = "action", label = L["Print status"], run = function() ns.Command("") end },
  }
end

-- Rebuild the shown tooltip when Shift or Alt changes (SPEC D-005: out of combat only).
function ns.OnModifier(key)
  if not (ns.db and ns.db.live) or InCombatLockdown() then return end
  if type(key) ~= "string" or not (key:find("SHIFT") or key:find("ALT")) then return end
  for _, tt in pairs({ GameTooltip, ItemRefTooltip }) do
    if tt and tt:IsShown() and tt.RefreshData and tt.GetPrimaryTooltipInfo and tt:GetPrimaryTooltipInfo() then
      tt:RefreshData()
    end
  end
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, e, key)
  if e == "MODIFIER_STATE_CHANGED" then ns.OnModifier(key) end
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Anchor.Init()
  events:RegisterEvent("MODIFIER_STATE_CHANGED")
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() ns.Command("") end })
end)

SLASH_AUGUR1 = "/augur"
SlashCmdList.AUGUR = function(msg)
  if not ns.db then return end
  local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(%S*)")
  ns.Command(cmd, arg)
end

function Augur_OnCompartmentClick()
  ns.Command("")
end
