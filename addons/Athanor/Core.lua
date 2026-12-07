-- Athanor · WoW: Forever (Interface 16001). Profession levelling planner (SPEC.md).
-- No secret-flagged data drives logic; the one event that can carry secrets (UNIT_SPELLCAST_SUCCEEDED) is tested
-- with issecretvalue before any use (Scan.lua, P-017).
local addonName, ns = ...
local L = ns.L
local format = string.format

local DEFAULTS = {
  version = 1,
  shown = true,          -- panel beside the profession window
  includeTrainer = true, -- plan with unlearned trainer recipes (marked Learn)
  buyRecipes = true,     -- plan with recipe items bought at the AH or a vendor seen selling them (D-021)
  house = "both",        -- "both" | 114 | 117
  exits = {},            -- { ah114, ah117, de, vendor } = bool: where products may go (D-017, D-022); filled from EXITS
  target = {},           -- [profession] = skill to plan to (else the current cap)
  trainer = {},          -- [recipe spell] = { skill, cost, level, at } from trainer visits (Scan.lua)
  trainerSeen = {},      -- [profession] = highest learn skill a scanned trainer listed (D-003)
  vendor = {},           -- [item] = copper per unit, from merchant visits (Scan.lua)
  log = {},              -- craft log: "time spell skillAtBegin skillAtSuccess" (Scan.lua, D-004)
  view = "route",        -- panel view: "route" | "profit" | "cooldowns" (D-007)
  chars = {},            -- ["Name-Realm"] = { name, realm, cd = { [spell] = ready at (server time; -1 unknown) } } (D-009)
  -- shopping = { at, prof, name, items = { { id, qty, house, src, via }, ... } }: written by the panel (D-010)
}

local EXITS = { "ah114", "ah117", "de", "vendor" } -- D-017/D-022: all on unless switched off

local function InitDB()
  AthanorDB = AthanorDB or {}
  local db = AthanorDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = type(v) == "table" and {} or v end
  end
  if type(db.exits) ~= "table" then db.exits = {} end
  if db.exits.ah ~= nil then -- 0.4.0's single AH switch becomes both houses' (D-022)
    for _, k in ipairs({ "ah114", "ah117" }) do
      if db.exits[k] == nil then db.exits[k] = db.exits.ah ~= false end
    end
    db.exits.ah = nil
  end
  for _, k in ipairs(EXITS) do
    if db.exits[k] == nil then db.exits[k] = true end
  end
  ns.db = db
end

-- Planner context for the profession on screen (SPEC D-001).
function ns.Context(state)
  local db, Ld = ns.db or DEFAULTS, ns.LADDER
  local houses = (db.house == 114 or db.house == 117) and { db.house } or (Ld and Ld.houses) or { 114, 117 }
  local deSkill
  local ench = state and state.enchanting
  if type(ench) == "number" and ench > 0 then deSkill = ench end
  return {
    houses = houses, learned = state and state.learned or {}, trainer = db.trainer, trainerSeen = db.trainerSeen,
    vendor = db.vendor, exits = db.exits,
    deSkill = deSkill, includeTrainer = db.includeTrainer, buyRecipes = db.buyRecipes ~= false,
  }
end

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

local function Say(msg) print(Stamp() .. "|cffd08a3cAthanor|r: " .. msg) end
ns.Say = Say

local function Usage()
  Say(L["/athanor (toggle panel) · target N · target cap · house both|horde|blackwater · trainer on|off · recipes on|off · exit horde|blackwater|ah|de|vendor on|off · view route|profit|cooldowns · polestar · cd · cd forget NAME · debug"])
end


-- exit names -> the switches they set (D-022: `ah` sets both houses)
local EXIT_ALIAS = { horde = { "ah114" }, blackwater = { "ah117" }, ah = { "ah114", "ah117" }, auction = { "ah114", "ah117" },
                     de = { "de" }, disenchant = { "de" }, vendor = { "vendor" } }

-- "selling to: auction house on · disenchant on · vendor off" (D-017).
local function ExitsLine()
  local ex = ns.db.exits
  local function S(k) return ex[k] ~= false and L["on"] or L["off"] end
  local line = format(L["products sell to: Horde AH %s · Blackwater AH %s · disenchant %s · vendor %s"], S("ah114"), S("ah117"),
    S("de"), S("vendor"))
  if ex.ah114 == false and ex.ah117 == false and ex.de == false and ex.vendor == false then
    line = line .. " · " .. L["products are worth nothing to the plan"]
  end
  return line
end

-- One path for the slash command and the Orrery menu (repo ADR 0003, rule 3).
local function Do(cmd, arg)
  local db = ns.db
  arg = arg or ""
  local state = ns.Scan and ns.Scan.State()
  if cmd == "" then
    db.shown = not db.shown
    Say(db.shown and L["panel on"] or L["panel off"])
  elseif cmd == "target" then
    if not (state and state.prof) then return Say(L["Open a profession first."]) end
    local n = tonumber(arg)
    db.target[state.prof] = (n and n > 0) and math.floor(n) or nil
    Say(db.target[state.prof] and format(L["planning to %d"], db.target[state.prof]) or L["planning to your cap"])
  elseif cmd == "house" then
    db.house = (arg == "horde" and 114) or (arg == "blackwater" and 117) or "both"
    Say(format(L["buying at: %s"], db.house == 114 and L["Horde"] or db.house == 117 and L["Blackwater"] or L["both houses"]))
  elseif cmd == "trainer" then
    db.includeTrainer = arg ~= "off"
    Say(db.includeTrainer and L["planning with trainer recipes"] or L["planning with known recipes only"])
  elseif cmd == "exit" then
    local which, onoff = arg:match("^(%S+)%s*(%S*)$")
    local keys = EXIT_ALIAS[which or ""]
    if which and not keys then return Usage() end
    if keys then
      if onoff ~= "on" and onoff ~= "off" then return Usage() end
      for _, k in ipairs(keys) do db.exits[k] = onoff == "on" end
    end
    Say(ExitsLine())
  elseif cmd == "recipes" then
    if arg ~= "on" and arg ~= "off" then return Usage() end
    db.buyRecipes = arg == "on"
    Say(db.buyRecipes and L["planning with recipes you can buy"] or L["planning without buying recipes"])
  elseif cmd == "polestar" then
    if ns.Star then ns.Star.ShowRoute() end
    return
  elseif cmd == "view" then
    if arg ~= "route" and arg ~= "profit" and arg ~= "cooldowns" then return Usage() end
    db.view = arg
  elseif cmd == "cd" then
    local who = arg:match("^forget%s+(.+)$")
    if who then
      Say(format(L["forgot %d character(s) named %s"], ns.Scan.Forget(who), who))
    else
      ns.Panel.PrintCooldowns(state)
    end
    return
  elseif cmd == "debug" then
    if not (state and state.prof) then return Say(L["Open a profession first."]) end
    ns.Panel.Debug(state)
    return
  else
    return Usage()
  end
  if ns.Panel then ns.Panel.Refresh() end
end

SLASH_ATHANOR1 = "/athanor"
SlashCmdList.ATHANOR = function(msg)
  if not ns.db then return end
  Do((msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$"))
end

-- Orrery's menu (repo ADR 0003): every row runs the same Do() as the slash command.
local function OrreryOptions()
  local db = ns.db
  local opts = {
    { type = "toggle", label = L["Panel"], get = function() return db.shown end,
      set = function(v) if db.shown ~= v then Do("") end end, -- the bare command toggles
      tip = L["The route panel beside the profession window."] },
    { type = "choice", label = L["View"], get = function() return db.view end, set = function(v) Do("view", v) end,
      values = { { "route", L["Route"] }, { "profit", L["Profit"] }, { "cooldowns", L["Cooldowns"] } } },
    { type = "choice", label = L["Buying at"],
      get = function() return db.house == 114 and "horde" or db.house == 117 and "blackwater" or "both" end,
      set = function(v) Do("house", v) end,
      values = { { "both", L["both houses"] }, { "horde", L["Horde"] }, { "blackwater", L["Blackwater"] } } },
    { type = "toggle", label = L["Plan with trainer recipes"], get = function() return db.includeTrainer end,
      set = function(v) Do("trainer", v and "on" or "off") end,
      tip = L["Off plans with the recipes you already know."] },
    { type = "toggle", label = L["Plan with recipes to buy"], get = function() return db.buyRecipes ~= false end,
      set = function(v) Do("recipes", v and "on" or "off") end,
      tip = L["Recipe items from the AH (or a vendor you've seen sell them) when they pay for themselves (D-021)."] },
    { type = "toggle", label = L["Sell at the Horde AH"], get = function() return db.exits.ah114 ~= false end,
      set = function(v) Do("exit", "horde " .. (v and "on" or "off")) end,
      tip = L["Off: the plan never counts on auctioning what you craft there (D-022)."] },
    { type = "toggle", label = L["Sell at the Blackwater AH"], get = function() return db.exits.ah117 ~= false end,
      set = function(v) Do("exit", "blackwater " .. (v and "on" or "off")) end },
    { type = "toggle", label = L["Disenchant products"], get = function() return db.exits.de ~= false end,
      set = function(v) Do("exit", "de " .. (v and "on" or "off")) end },
    { type = "toggle", label = L["Sell products to vendors"], get = function() return db.exits.vendor ~= false end,
      set = function(v) Do("exit", "vendor " .. (v and "on" or "off")) end },
    { type = "action", label = L["Plan to your skill cap"], run = function() Do("target", "cap") end,
      tip = L["For the profession on screen."] },
    { type = "action", label = L["Print cooldowns"], run = function() Do("cd") end },
  }
  if ns.Star and ns.Star.Available() then
    opts[#opts + 1] = { type = "action", label = L["Route in Polestar"], run = function() Do("polestar") end,
      tip = L["Open the route as a Polestar guide (D-020)."] }
  end
  return opts
end

function ns.RegisterOrrery()
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() Do("") end })
end

function Athanor_OnCompartmentClick()
  SlashCmdList.ATHANOR("")
end

-- Last, so ns.RegisterOrrery exists when the load callback runs.
EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  if ns.Scan then ns.Scan.Init() end
  if ns.Panel then ns.Panel.Init() end
  if ns.Star then ns.Star.Init() end -- Polestar is an OptionalDep: loaded before us when installed (D-020)
  ns.RegisterOrrery()
end)
