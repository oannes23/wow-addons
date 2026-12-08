-- Augur · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT). SPEC.md, repo ADR 0004.
-- Tooltips at the cursor; a glance by default, Shift for detail, Alt for IDs; other addons' rows in one place.
local addonName, ns = ...
local L = ns.L

local pairs, ipairs, type, print, format, tconcat, tostring, pcall = pairs, ipairs, type, print, string.format, table.concat, tostring, pcall

local DEFAULTS = { version = 1, anchor = "all", hint = true, live = true, debug = false }
local ANCHORS = { all = true, world = true, off = true }

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date = date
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
  elseif (cmd == "hint" or cmd == "live" or cmd == "debug") and (arg == "on" or arg == "off") then
    db[cmd] = arg == "on"
    ns.Say(format(cmd == "hint" and L["Hint line: %s."] or cmd == "live" and L["Live Shift/Alt while hovering: %s."]
      or L["Debug lines on Shift/Alt: %s."], OnOff(db[cmd])))
  else
    local p = ns.Providers.Summary()
    ns.Say(format(L["Follow cursor: %s · hint %s · live %s · rows from: %s"], ANCHOR_LABEL[db.anchor], OnOff(db.hint),
      OnOff(db.live), #p > 0 and tconcat(p, ", ") or L["Augur only"]))
    ns.Say(L["/augur anchor all|world|off · hint on|off · live on|off · debug on|off. Hold Shift for more, Alt for IDs."])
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

-- Rebuild the shown tooltip when Shift or Alt changes (SPEC D-005: out of combat only). Blizzard's own order
-- (GameTooltip_OnUpdate, Blizzard_GameTooltip/Mainline/GameTooltip.lua:451, SPEC D-005 amendment): the owner's
-- UpdateTooltip (bag, bank, merchant and auction rows rebuild themselves, SetOwner included), else the tooltip's own,
-- else RefreshData (RebuildFromTooltipInfo). Returns the path taken, for /augur debug.
local function OwnerOf(tt)
  local ok, owner = pcall(tt.GetOwner, tt)
  return ok and type(owner) == "table" and owner or nil
end

local function OwnerName(owner)
  if not owner then return "none" end
  local ok, name = pcall(function() return owner.GetName and owner:GetName() end)
  return ok and type(name) == "string" and name or "unnamed"
end

function ns.Refresh(tt)
  if not tt:IsShown() then return "not shown" end
  local owner = OwnerOf(tt)
  local path, ok
  if owner and type(owner.UpdateTooltip) == "function" then
    path, ok = "owner.UpdateTooltip", pcall(owner.UpdateTooltip, owner)
  elseif type(tt.UpdateTooltip) == "function" then
    path, ok = "tooltip.UpdateTooltip", pcall(tt.UpdateTooltip, tt)
  elseif tt.RefreshData and tt.GetPrimaryTooltipInfo and tt:GetPrimaryTooltipInfo() then
    path, ok = "RefreshData", pcall(tt.RefreshData, tt)
  else
    return "none (no owner or tooltip refresh, no tooltip info)"
  end
  if tt:IsShown() then tt:Show() end -- Show on a shown tooltip re-measures it for the lines we added
  return ok and path or (path .. " (error)")
end

local TOOLTIPS = { { "GameTooltip", function() return GameTooltip end }, { "ItemRefTooltip", function() return ItemRefTooltip end } }

function ns.OnModifier(key, down)
  local db = ns.db
  if not db then return end
  local isMod = type(key) == "string" and (key:find("SHIFT") or key:find("ALT")) and true or false
  local combat = InCombatLockdown()
  local dbg = db.debug
  if not dbg and (not db.live or combat or not isMod) then return end
  local head = format("%s %s", tostring(key), tostring(down))
  if not isMod then ns.Say(format(L["modifier %s: ignored (not Shift or Alt)"], head)) return end
  if not db.live then ns.Say(format(L["modifier %s: skipped (live off)"], head)) return end
  if combat then ns.Say(format(L["modifier %s: skipped (combat)"], head)) return end
  local any
  for _, t in ipairs(TOOLTIPS) do
    local tt = t[2]()
    if tt and tt:IsShown() then
      any = true
      local path = ns.Refresh(tt)
      if dbg then ns.Say(format(L["modifier %s: %s, owner %s, %s"], head, t[1], OwnerName(OwnerOf(tt)), path)) end
    end
  end
  if dbg and not any then ns.Say(format(L["modifier %s: no tooltip shown"], head)) end
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, e, key, down)
  if e == "MODIFIER_STATE_CHANGED" then ns.OnModifier(key, down) end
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
