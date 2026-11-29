-- QuestTrackerSort · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT)
-- Reorders the Quests tracker by rewriting the quest watch list (SPEC D-001).
-- No secret values involved; no Blizzard functions hooked (D-002).
local addonName, ns = ...
local L = ns.L
local Sort, UI = ns.Sort, ns.UI

local DEFAULTS = {
  version = 1,
  mode = "distance",
  interval = 60,
  bucketYards = 50,
  insertMode = "prepend", -- AddQuestWatch inserts at index 1 [INGAME 2026-11-07]; still self-verified (D-006)
  debug = false,
}
local MIN_INTERVAL = 10

local function InitDB()
  QuestTrackerSortDB = QuestTrackerSortDB or {}
  local db = QuestTrackerSortDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  if db.mode ~= "distance" and db.mode ~= "level" then db.mode = DEFAULTS.mode end
  ns.db = db
end

-- Distance re-check timer: only runs in distance mode (D-004).
local ticker
local function RestartTicker()
  if ticker then ticker:Cancel(); ticker = nil end
  if ns.db.mode == "distance" then
    ticker = C_Timer.NewTicker(ns.db.interval, function() Sort.Apply(false) end)
  end
end

function ns.SetMode(mode)
  if InCombatLockdown() then
    print("|cff88ccffQTS|r", L.MODE_LOCKED_COMBAT)
    return
  end
  ns.db.mode = mode
  UI.UpdateToggle()
  RestartTicker()
  Sort.Apply(true)
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event)
  if event == "QUEST_WATCH_LIST_CHANGED" then
    if not Sort.busy then Sort.Schedule(0.5) end
  elseif event == "PLAYER_REGEN_DISABLED" then
    UI.SetLocked(true)
  elseif event == "PLAYER_REGEN_ENABLED" then
    UI.SetLocked(false)
    if Sort.pending then Sort.Schedule(1) end
  elseif event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "PLAYER_ENTERING_WORLD" then
    -- Blizzard calls SortQuestWatches on these; re-apply after it.
    Sort.Schedule(1)
  end
end)

EventUtil.ContinueOnPlayerLogin(function()
  EventUtil.ContinueOnAddOnLoaded("Blizzard_ObjectiveTracker", UI.Create)
  for _, e in ipairs({ "QUEST_WATCH_LIST_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "PLAYER_ENTERING_WORLD" }) do
    events:RegisterEvent(e)
  end
  RestartTicker()
  Sort.Schedule(2)
end)

local function Status()
  print("|cff88ccffQTS|r", L.STATUS:format(ns.db.mode, ns.db.interval, ns.db.insertMode,
    tostring(Sort.unsupported), tostring(Sort.pending)))
end

-- One path for the slash command and the Orrery menu (repo ADR 0003, rule 3).
local function Do(cmd, arg)
  if cmd == "" or cmd == "toggle" then
    ns.SetMode(ns.db.mode == "level" and "distance" or "level")
    Status()
  elseif cmd == "distance" or cmd == "level" then
    ns.SetMode(cmd)
    Status()
  elseif cmd == "refresh" then
    Sort.Apply(true)
  elseif cmd == "interval" and tonumber(arg) then
    ns.db.interval = math.max(MIN_INTERVAL, tonumber(arg))
    RestartTicker()
    Status()
  elseif cmd == "debug" then
    ns.db.debug = not ns.db.debug
    print("|cff88ccffQTS|r debug", ns.db.debug)
  elseif cmd == "status" then
    Status()
  else
    print("|cff88ccffQTS|r", L.USAGE)
  end
end

SLASH_QUESTTRACKERSORT1 = "/qts"
SLASH_QUESTTRACKERSORT2 = "/questtrackersort"
SlashCmdList.QUESTTRACKERSORT = function(msg)
  Do((msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$"))
end

-- Orrery's menu (repo ADR 0003). Left out: toggle (the Sort-by choice covers it) and debug.
local function OrreryOptions()
  return {
    { type = "choice", label = L["Sort by"], get = function() return ns.db.mode end, set = function(v) Do(v) end,
      values = { { "distance", L.MODE_DISTANCE }, { "level", L.MODE_LEVEL } },
      tip = L["Distance: closest first. Level: lowest first. Locked during combat."] },
    { type = "choice", label = L["Re-check distance every"], get = function() return ns.db.interval end,
      set = function(v) Do("interval", v) end,
      values = { { 30, L["30 seconds"] }, { 60, L["1 minute"] }, { 120, L["2 minutes"] }, { 300, L["5 minutes"] } },
      tip = L["Only used in distance mode."] },
    { type = "action", label = L["Re-sort now"], run = function() Do("refresh") end, tip = L.REFRESH_TIP_HINT },
    { type = "action", label = L["Print status"], run = function() Do("status") end },
  }
end

local function RegisterOrrery()
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() Do("toggle") end })
end

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  RegisterOrrery()
end)

function QuestTrackerSort_OnCompartmentClick()
  SlashCmdList.QUESTTRACKERSORT("toggle")
end
