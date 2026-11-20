-- Wuwei · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT)
-- Phase 1: plan data, tooltip line, AH side panel, house detection. Phase 2: post helper, trade ledger.
-- Phase 2b: steals watchlist scan (Steals.lua). Phase 2c: two-house price block on tooltips (Prices.lua).
-- 0.8.0: vendor flips (Vendor.lua), Athanor shopping list (Shop.lua), best-exit line, when to post (Markets.lua).
-- No AH data here is secret-valued.
local addonName, ns = ...

local format = string.format

local DEFAULTS = {
  version = 1,
  enabled = true, -- master switch: tooltip line and panel
  tooltip = true,
  post = true, -- post-helper info box
  shuttle = false, -- faction <-> Blackwater shuttle plays (SPEC D-028); off = faction side only, shuttle as info
  steals = true, -- steals watchlist: scan button, harvest, alerts, tooltip line (SPEC D-040)
  stealsSound = true, -- alert sound on a new steal
  prices = "full", -- two-house price block on item tooltips: "full" | "short" | "off" (SPEC D-044)
  vendor = true, -- vendor flip alerts at merchants (SPEC D-061); WuweiDB.vendorStock remembers limited-stock flips
  house = nil, -- manual override (house id); nil = auto-detect
}

local function InitDB()
  WuweiDB = WuweiDB or {}
  local db = WuweiDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  ns.db = db
end

local function Say(msg) print("|cff00ccffWuwei|r " .. msg) end

local function Status()
  local Plan, p = ns.Plan, ns.Plan.Get()
  local house, reason, confident = ns.House.Detect()
  local n = 0
  if p and p.items then for _ in pairs(p.items) do n = n + 1 end end
  Say(format("enabled: %s", tostring(ns.db.enabled)))
  Say(format("house: %s (%s)", tostring(house), reason))
  if not confident then
    Say("house detection is NOT confident (not at a recognised AH): the ledger will not judge your auctions here. "
      .. "Set it with /wuwei house <id> (111 Alliance, 114 Horde, 117 Blackwater).")
  end
  Say(format("plan source: %s | generated: %s | age: %s | items: %d",
    Plan.IsBuiltin() and "BUILTIN SAMPLE (no Data/Plan.lua)" or tostring(p.source), tostring(p and p.generated),
    Plan.AgeText(), n))
  Say(format("plays at this house: %d | shuttle: %s%s", #Plan.Plays(house), ns.db.shuttle and "on" or "off",
    ns.db.shuttle and "" or format(" (%d shuttle items shown as info only)", Plan.ShuttleHidden(house))))
  Say(format("ledger entries: %d | post helper: %s", #ns.Ledger.Entries(), tostring(ns.db.post)))
  Say(ns.Steals.StatusLine())
  Say(ns.Prices.StatusLine())
  local remembered = 0
  for _, v in pairs(type(ns.db.vendorStock) == "table" and ns.db.vendorStock or {}) do
    if type(v) == "table" and type(v.items) == "table" then for _ in pairs(v.items) do remembered = remembered + 1 end end
  end
  Say(format("vendor flips: %s · %d limited-stock items remembered (/wuwei vendors)", ns.db.vendor == false and "off" or "on",
    remembered))
  if ns.Vendor.lastError then Say("vendor check error: " .. ns.Vendor.lastError) end
end

local function Probe()
  local mapID = C_Map.GetBestMapForUnit("player")
  local info = mapID and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
  Say(format("uiMapID: %s | mapName: %s | zone: %s | subzone: %s | faction: %s",
    tostring(mapID), tostring(info and info.name), GetZoneText(), GetSubZoneText(), tostring(UnitFactionGroup("player"))))
end

local function OnSlash(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "" or cmd == "status" then
    Status()
  elseif cmd == "house" then
    if ns.House.Set(rest) then
      Say(format("house override: %s", ns.db.house and tostring(ns.db.house) or "auto"))
      if ns.Panel.Refresh then ns.Panel.Refresh() end
    else
      Say("usage: /wuwei house <id|auto>  (111 Alliance, 114 Horde, 117 Blackwater)")
    end
  elseif cmd == "toggle" then
    ns.db.enabled = not ns.db.enabled
    if not ns.db.enabled then ns.Panel.Hide() ns.Post.Hide() ns.Keys.Banner.Hide() ns.Steals.Stop("off") ns.Vendor.Hide() end
    Say(format("enabled: %s", tostring(ns.db.enabled)))
  elseif cmd == "shuttle" then
    local arg = rest:lower()
    if arg == "on" then ns.db.shuttle = true
    elseif arg == "off" then ns.db.shuttle = false
    elseif arg == "" then ns.db.shuttle = not ns.db.shuttle end
    Say(format("shuttle: %s", ns.db.shuttle and "on (buy at your faction AH, sell at Blackwater)"
      or "off (faction AH only; shuttle spreads shown as info in tooltips)"))
    if ns.Panel.Refresh then ns.Panel.Refresh() end
    if ns.Keys.Rebuild then ns.Keys.Rebuild() ns.Keys.Banner.Refresh() end
  elseif cmd == "probe" then
    Probe()
  elseif cmd == "post" then
    ns.db.post = not ns.db.post
    if not ns.db.post then ns.Post.Hide() end
    Say(format("post helper: %s", tostring(ns.db.post)))
  elseif cmd == "ledger" then
    local sub, arg = rest:match("^(%S*)%s*(%S*)")
    if sub == "clear" then
      if arg == "confirm" then
        ns.Ledger.Clear()
        Say("ledger cleared")
      else
        Say("this deletes all ledger entries. Run: /wuwei ledger clear confirm")
      end
    else
      for _, line in ipairs(ns.Ledger.Summary()) do Say(line) end
    end
  elseif cmd == "keys" then
    ns.Keys.Slash(rest)
  elseif cmd == "steals" then
    ns.Steals.Slash(rest)
  elseif cmd == "vendor" or cmd == "vendors" then
    ns.Vendor.Slash(cmd, rest)
  elseif cmd == "prices" then
    if ns.Prices.Slash(rest) then
      Say(ns.Prices.StatusLine())
    else
      Say("usage: /wuwei prices [full | short | off]  (no argument cycles)")
    end
  else
    Say("usage: /wuwei [status | house <id|auto> | toggle | shuttle [on|off] | post | ledger [clear confirm] | keys [default] | "
      .. "steals [on|off|scan|sound] | prices [full|short|off] | vendor [on|off] | vendors [clear] | probe]")
  end
end

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Tooltip.Init()
  ns.Panel.Init()
  ns.Ledger.Init()
  ns.Mail.Init()
  ns.Post.Init()
  ns.Keys.Init()
  ns.Steals.Init()
  ns.Vendor.Init()
end)

SLASH_WUWEI1 = "/wuwei"
SlashCmdList.WUWEI = OnSlash

function Wuwei_OnCompartmentClick()
  SlashCmdList.WUWEI("")
end
