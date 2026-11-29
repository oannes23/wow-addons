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
  house = "both",        -- "both" | 114 | 117
  target = {},           -- [profession] = skill to plan to (else the current cap)
  trainer = {},          -- [recipe spell] = { skill, cost, level, at } from trainer visits (Scan.lua)
  trainerSeen = {},      -- [profession] = highest learn skill a scanned trainer listed (D-003)
  vendor = {},           -- [item] = copper per unit, from merchant visits (Scan.lua)
  log = {},              -- craft log: "time spell skillAtBegin skillAtSuccess" (Scan.lua, D-004)
  view = "route",        -- panel view: "route" | "profit" | "cooldowns" (D-007)
  chars = {},            -- ["Name-Realm"] = { name, realm, cd = { [spell] = ready at (server time; -1 unknown) } } (D-009)
  -- shopping = { at, prof, name, items = { { id, qty, house, src, via }, ... } }: written by the panel (D-010)
}

local function InitDB()
  AthanorDB = AthanorDB or {}
  local db = AthanorDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = type(v) == "table" and {} or v end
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
    vendor = db.vendor,
    deSkill = deSkill, includeTrainer = db.includeTrainer,
  }
end

local function Say(msg) print("|cffd08a3cAthanor|r: " .. msg) end
ns.Say = Say

local function Usage()
  Say(L["/athanor (toggle panel) · target N · target cap · house both|horde|blackwater · trainer on|off · view route|profit|cooldowns · cd · cd forget NAME · debug"])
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
  return {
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
    { type = "action", label = L["Plan to your skill cap"], run = function() Do("target", "cap") end,
      tip = L["For the profession on screen."] },
    { type = "action", label = L["Print cooldowns"], run = function() Do("cd") end },
  }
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
  ns.RegisterOrrery()
end)
