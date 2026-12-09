-- Wuwei · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT)
-- Phase 1: plan data, tooltip line, AH side panel, house detection. Phase 2: post helper, trade ledger.
-- Phase 2b: steals watchlist scan (Steals.lua). Phase 2c: two-house price block on tooltips (Prices.lua).
-- 0.8.0: vendor flips (Vendor.lua), Athanor shopping list (Shop.lua), best-exit line, when to post (Markets.lua).
-- No AH data here is secret-valued.
local addonName, ns = ...

local format = string.format
local L = ns.L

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
  carry = true, -- carry list (Data/Carry.lua, SPEC D-073): key queue, tooltip line, listing verdict
  snipeGold = 200000, -- D-074: most copper one snipe quote may spend (20g)
  house = nil, -- manual override (house id); nil = auto-detect
}

local function InitDB()
  WuweiDB = WuweiDB or {}
  local db = WuweiDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  db.postFill, db.postFillSet = nil, nil -- D-101: the auto-fill is gone (Accept sets the price); drop its settings
  ns.db = db
end

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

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
  Say((Plan.FreshnessLine())) -- D-088
  Say(format("plays at this house: %d | shuttle: %s%s", #Plan.Plays(house), ns.db.shuttle and "on" or "off",
    ns.db.shuttle and "" or format(" (%d shuttle items shown as info only)", Plan.ShuttleHidden(house))))
  Say(format("ledger entries: %d | post helper: %s", #ns.Ledger.Entries(), tostring(ns.db.post)))
  Say(ns.Steals.StatusLine())
  Say(ns.Prices.StatusLine())
  Say(ns.Carry.StatusLine())
  Say(ns.Role.StatusLine())
  Say(format(L["suggested: %s · %d open · reposts: %s · sync: %s"], ns.db.suggest == false and L["off"] or L["on"],
    #ns.Proposals.Open(), ns.db.reposts == false and L["off"] or L["on"],
    ns.Sync.Pending() and L["pending (/wuwei sync)"] or L["nothing new"]))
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

-- One dispatch for /wuwei and the Orrery menu (SPEC D-070, ADR 0003 rule 3): both call Do(cmd, rest).
local function Do(cmd, rest)
  cmd = (cmd or ""):lower()
  rest = rest or ""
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
    if not ns.db.enabled then ns.Panel.Hide() ns.Post.Hide() ns.Keys.Banner.Hide() ns.Steals.Stop("off") ns.Sellers.StopSweep("off") ns.Vendor.Hide() end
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
    local sub, arg = rest:lower():match("^(%S*)%s*(%S*)")
    if sub == "fill" then -- D-101: the auto-fill is gone
      Say(L["Post fill was replaced: with an item in the Sell tab, press Accept to set the carry price."])
      return
    elseif sub == "debug" then -- 0.21.1: what the post box saw and decided
      for _, line in ipairs(ns.Post.DebugLines()) do Say(line) end
      return
    end
    ns.db.post = not ns.db.post
    if not ns.db.post then ns.Post.Hide() end
    Say(format("post helper: %s", tostring(ns.db.post)))
  elseif cmd == "carry" then
    local arg = rest:lower()
    if arg == "on" then ns.db.carry = true elseif arg == "off" then ns.db.carry = false end
    Say(ns.Carry.StatusLine())
    if arg == "" then for _, line in ipairs(ns.Carry.ListLines(ns.House.Detect())) do Say(line) end end
    if ns.Keys.Rebuild then ns.Keys.Rebuild() ns.Keys.Banner.Refresh() end
  elseif cmd == "ledger" then
    local sub, arg = rest:match("^(%S*)%s*(%S*)")
    if sub == "epoch" then -- D-084: /wuwei ledger epoch <capital, e.g. 150g>
      local cap = ns.Keys.ParseMoney and ns.Keys.ParseMoney(arg)
      if not cap then Say("usage: /wuwei ledger epoch <starting capital, e.g. 150g>") return end
      ns.Ledger.SetEpoch(cap)
      Say(ns.Ledger.EpochLine())
    elseif sub == "clear" then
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
  elseif cmd == "snipe" then -- D-074
    local arg = rest:lower()
    if arg == "off" or arg == "stop" then
      ns.Keys.SnipeSet(nil)
      Say("snipe: off")
    elseif arg == "log" then
      for _, line in ipairs(ns.Keys.SnipeLogLines()) do Say(line) end
    else
      -- "<link> [price]" or "<id> [price]"; the price (e.g. 1s60) sets the snipe price by hand (D-076).
      local id, tail = rest:match("item:(%d+)[^|]*|h.-|h|r%s*(.*)$")
      if not id then id, tail = rest:match("^%s*(%d+)%s*(.-)%s*$") end
      if not id then id, tail = rest:match("item:(%d+)"), "" end
      id = tonumber(id or "")
      local fixed = tail and tail ~= "" and ns.Keys.ParseMoney(tail) or nil
      if id and (not tail or tail == "" or fixed) then
        ns.Keys.SnipeSet(id, fixed)
        Say(format("snipe: %s, snipe price %s. Press the snipe key at the auction house: refresh, then buy the cheap "
          .. "units, then confirm. /wuwei snipe off to stop.", C_Item.GetItemNameByID(id) or ("item " .. id),
          fixed and ns.Plan.Money(fixed) or "auto (80% of the wall, after cut and expected deposit)"))
      else
        Say("usage: /wuwei snipe <item link or id> [price, e.g. 1s60] | off | log")
      end
    end
    if ns.Keys.Banner then ns.Keys.Banner.Refresh() end
  elseif cmd == "steals" then
    ns.Steals.Slash(rest)
  elseif cmd == "camp" then -- D-078
    ns.Camp.Slash(rest)
  elseif cmd == "role" then -- D-081
    Say(ns.Role.Slash(rest))
    if ns.Keys.Banner then ns.Keys.Banner.Refresh() end
    if ns.MailHand then ns.MailHand.Refresh() end
  elseif cmd == "planbuys" then -- D-087
    local a = (rest or ""):lower()
    if a == "on" then ns.db.planBuys = true elseif a == "off" then ns.db.planBuys = nil
    elseif a == "" then ns.db.planBuys = not ns.db.planBuys or nil
    else Say("usage: /wuwei planbuys [on|off]") return end
    Say(ns.db.planBuys and ns.L["plan buys: on (the daily plan's strategy B buys join the key queue)"]
      or ns.L["plan buys: off (the key queue buys only from the carry list)"])
    if ns.Keys.Rebuild then ns.Keys.Rebuild() end
    if ns.Keys.Banner then ns.Keys.Banner.Refresh() end
  elseif cmd == "suggest" then -- D-089
    for _, line in ipairs(ns.Proposals.Slash(rest)) do Say(line) end
  elseif cmd == "sync" then -- D-091
    local msg = ns.Sync.Slash(rest)
    if msg then Say(msg) end
    ns.Suggest.Refresh()
  elseif cmd == "reposts" then -- D-090
    local a = (rest or ""):lower()
    if a == "on" then ns.db.reposts = nil elseif a == "off" then ns.db.reposts = false
    elseif a ~= "" then Say("usage: /wuwei reposts [on|off]") return end
    Say(format(L["reposts: %s (%d offered at this house)"], ns.db.reposts == false and L["off"] or L["on"],
      ns.Repost.Count(ns.House.Detect())))
    if ns.Keys.Rebuild then ns.Keys.Rebuild() ns.Keys.Banner.Refresh() end
  elseif cmd == "want" or cmd == "unwant" or cmd == "wanted" then -- D-103: the wanted list
    ns.Wanted.Slash(cmd, rest)
    if ns.Steals.ResetWanted then ns.Steals.ResetWanted() end
  elseif cmd == "sets" then -- D-106: wanted sets, Auto/On/Off per set
    for _, line in ipairs(ns.Wanted.SetsSlash(rest)) do Say(line) end
    if ns.Steals.ResetWanted then ns.Steals.ResetWanted() end
    if ns.Panel.Refresh then ns.Panel.Refresh() end
  elseif cmd == "sellers" then -- D-105: seller sightings (counts only) and the seller sweep
    for _, line in ipairs(ns.Sellers.Slash(rest)) do Say(line) end
  elseif cmd == "stock" then -- D-102: the bank alt's inventory snapshot
    for _, line in ipairs(ns.Inventory.Slash(rest)) do Say(line) end
  elseif cmd == "partner" then -- D-086
    Say(ns.MailHand.Slash(rest))
  elseif cmd == "list" then -- D-082
    ns.CarryList.Toggle()
  elseif cmd == "vendor" or cmd == "vendors" then
    ns.Vendor.Slash(cmd, rest)
  elseif cmd == "prices" then
    if ns.Prices.Slash(rest) then
      Say(ns.Prices.StatusLine())
    else
      Say("usage: /wuwei prices [full | short | off]  (no argument cycles)")
    end
  else
    Say("usage: /wuwei [status | house <id|auto> | toggle | shuttle [on|off] | post [debug] | carry [on|off] | snipe <item>|off|log | ledger [clear confirm] | keys [default|sell on|off] | "
      .. "role [bank|none] | planbuys [on|off] | suggest [on|off|apply <n>|dismiss <n>] | reposts [on|off] | sync [on|off] | partner <Name Surname>|clear | stock [item] | sellers [sweep|study|stop|debug] | want <item> [price|auto] [qty] [tag] | unwant <item> | wanted | sets [<id> auto|on|off] | list | camp [ah|mail|bank|probe] | steals [on|off|wanted|all|scan|sound] | prices [full|short|off] | vendor [on|off] | vendors [clear] | probe]")
  end
end

local function OnSlash(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  Do(cmd, rest)
end

-- D-106: a "Wanted sets" header and one Auto/On/Off choice per catalog set, built from the data at registration (none
-- when the data has no catalog; "other" is always on, so it gets no option). The Auto value's label shows what Auto
-- does now; get() refreshes it, as Orrery reads the values after calling get each time the menu opens.
local function SetOptions(L)
  local W, out = ns.Wanted, {}
  local ok, sets = pcall(W.Sets)
  if not ok or type(sets) ~= "table" then return out end
  local KIND_TIP = { holiday = L["Auto follows the holiday's window from the calendar."],
    always = L["Auto: on unless you turn it off."], manual = L["Auto: off unless you turn it on."] }
  for _, s in ipairs(sets) do
    if not s.implicit then
      if #out == 0 then out[1] = { type = "header", label = L["Wanted sets"] } end
      local id = s.id
      local values = { { "auto", format(L["Auto (%s)"], s.autoWhy) }, { "on", L["On"] }, { "off", L["Off"] } }
      local tip = (KIND_TIP[s.kind] or "") .. ((s.event or s.note) and (" " .. (s.note or s.event)) or "")
      out[#out + 1] = { type = "choice", label = format(L["%s (%d items)"], s.label, s.n), values = values, tip = tip,
        get = function()
          for _, x in ipairs(W.Sets()) do
            if x.id == id then
              values[1][2] = format(L["Auto (%s)"], x.autoWhy)
              return x.state
            end
          end
          return "auto"
        end,
        set = function(v) Do("sets", id .. " " .. v) end }
    end
  end
  return out
end

-- Orrery menu (SPEC D-070): every set/run goes through Do, so chat lines, panel refreshes and hides match the slash.
-- Slash toggles that only flip (toggle, post) are called only when the wanted value differs from the current one.
local function OrreryOptions()
  local L = ns.L
  local function flip(cmd, want, cur)
    if (want and true or false) ~= (cur and true or false) then Do(cmd) end
  end
  local opts = {
    { type = "action", label = L["Open carry list"], run = function() Do("list") end,
      tip = L["Review and edit the smuggle plan: routes, prices, quantities."] },
    { type = "toggle", label = L["This character is the bank alt"], get = function() return ns.Role.Me() == "bank" end,
      set = function(v) Do("role", v and "bank" or "none") end,
      tip = L["Trading (key queue, carry verdict, trading ledger) runs on bank alts; other characters get tooltips, steal scans and the snipe key."] },
    { type = "toggle", label = L["Enabled"], get = function() return ns.db.enabled end,
      set = function(v) flip("toggle", v, ns.db.enabled) end, tip = L["Master switch: tooltip line and panel."] },
    { type = "toggle", label = L["Post helper"], get = function() return ns.db.post end,
      set = function(v) flip("post", v, ns.db.post) end },
    { type = "toggle", label = L["Carry list"], get = function() return ns.db.carry ~= false end,
      set = function(v) Do("carry", v and "on" or "off") end, tip = L["The smuggle plan: key queue, tooltip line, listing verdict."] },
    { type = "toggle", label = L["Plan buys (strategy B)"], get = function() return ns.db.planBuys == true end,
      set = function(v) Do("planbuys", v and "on" or "off") end,
      tip = L["Off: the key queue buys only from the carry list. On: the daily plan's endgame-accumulation buys join it."] },
    { type = "toggle", label = L["Show Suggested"], get = function() return ns.db.suggest ~= false end,
      set = function(v) Do("suggest", v and "on" or "off") end,
      tip = L["Carry-list edits the pipeline suggests, with Apply and Dismiss (bank alts only)."] },
    { type = "toggle", label = L["Repost queue"], get = function() return ns.db.reposts ~= false end,
      set = function(v) Do("reposts", v and "on" or "off") end,
      tip = L["Offers to reprice your undercut auctions in the key queue, after a live check."] },
    { type = "toggle", label = L["Sync button reloads the UI"], get = function() return ns.db.syncReload ~= false end,
      set = function(v) Do("sync", v and "on" or "off") end,
      tip = L["Off: the Sync button only prints the /reload hint."] },
    { type = "toggle", label = L["Shuttle plays"], get = function() return ns.db.shuttle end,
      set = function(v) Do("shuttle", v and "on" or "off") end,
      tip = L["Buy at your faction house, sell at Blackwater."] },
    { type = "choice", label = L["Price block on tooltips"], get = function() return ns.Prices.Mode() end,
      set = function(v) Do("prices", v) end,
      values = { { "full", L["Full"] }, { "short", L["Short"] }, { "off", L["Off"] } } },
    { type = "choice", label = L["House"],
      get = function() return ns.db.house and tostring(ns.db.house) or "auto" end,
      set = function(v) Do("house", v) end,
      values = { { "auto", L["Auto-detect"] }, { "111", L["111 Alliance"] }, { "114", L["114 Horde"] },
        { "117", L["117 Blackwater"] } } },
    { type = "header", label = L["Steals"] },
    { type = "toggle", label = L["Steals watchlist"], get = function() return ns.db.steals end,
      set = function(v) Do("steals", v and "on" or "off") end },
    { type = "toggle", label = L["Scan the wanted list only"], get = function() return ns.db.stealsMode == "wanted" end,
      set = function(v) Do("steals", v and "wanted" or "all") end,
      tip = L["On: the scan checks only your wanted list and carry buy lines. Off: the whole watchlist, wanted lines first."] },
    { type = "toggle", label = L["Steal alert sound"], get = function() return ns.db.stealsSound ~= false end,
      set = function(v) Do("steals", "sound " .. (v and "on" or "off")) end },
    { type = "toggle", label = L["Depth checks after a scan"], get = function() return ns.db.stealsDepth ~= false end,
      set = function(v) Do("steals", "depth " .. (v and "on" or "off")) end },
    { type = "action", label = L["Scan steals"], run = function() Do("steals", "scan") end,
      tip = L["Needs the auction house open."] },
    { type = "action", label = L["Check open rows"], run = function() Do("steals", "check") end },
    { type = "action", label = L["Stop the scan"], run = function() Do("steals", "stop") end },
  }
  for _, o in ipairs(SetOptions(L)) do opts[#opts + 1] = o end -- D-106
  local rest = {
    { type = "header", label = L["Vendors"] },
    { type = "toggle", label = L["Vendor flip alerts"], get = function() return ns.db.vendor ~= false end,
      set = function(v) Do("vendor", v and "on" or "off") end },
    { type = "action", label = L["Print remembered vendor flips"], run = function() Do("vendors") end },
    { type = "header", label = L["Reports"] },
    { type = "action", label = L["Print the status"], run = function() Do("status") end },
    { type = "action", label = L["Print the ledger summary"], run = function() Do("ledger") end },
    { type = "toggle", label = L["] loads the next item into the Sell tab"], get = function() return ns.db.keysSellSelect == true end,
      set = function(v) Do("keys", v and "sell on" or "sell off") end,
      tip = L["At the sell house, Accept loads the next carry item from your bags into Blizzard's Sell tab and a second Accept sets the price; Skip holds it for this visit and loads the next. You still click Post. Off until the in-game taint check passes (checklist 24)."] },
    { type = "action", label = L["Print the key bindings"], run = function() Do("keys") end },
    { type = "action", label = L["Bind the default keys"], run = function() Do("keys", "default") end,
      tip = L["Binds only keys that are free; never in combat."] },
  }
  for _, o in ipairs(rest) do opts[#opts + 1] = o end
  return opts
end

function ns.RegisterOrrery()
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() Do("list") end }) -- D-082: the rim menu's Open is the carry list
end

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Tooltip.Init()
  ns.Panel.Init()
  ns.Ledger.Init()
  ns.Mail.Init()
  ns.Post.Init()
  ns.Keys.Init()
  ns.MailHand.Init()
  ns.Steals.Init()
  ns.Sellers.Init() -- D-105: after the Data files, so ns.SELLERS.through prunes
  ns.Vendor.Init()
  ns.Suggest.Init()
  ns.RegisterOrrery()
end)

SLASH_WUWEI1 = "/wuwei"
SlashCmdList.WUWEI = OnSlash

function Wuwei_OnCompartmentClick()
  SlashCmdList.WUWEI("")
end
