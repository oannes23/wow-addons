-- Repose · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT)
-- Rested XP as a share of the rested cap, with time to full (SPEC). Nothing here is secret (SPEC viability table): XP,
-- rest state and traits are plain values. Player state written: none; only ReposeDB.
local addonName, ns = ...
local L = ns.L
local R = ns.Rested

local type, pairs, ipairs, pcall, format, print = type, pairs, ipairs, pcall, string.format, print

local DEFAULTS = { version = 1, bar = "always", chars = {} }
local BAR_MODES = { always = true, hover = true, off = true }

-- Well Rested (SPEC: Legacy Adventure tree; node 110301, entry 136855, spell 1225478).
local WR_NODE, WR_ENTRY, WR_SPELL = 110301, 136855, 1225478

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date = date
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

local function Say(msg) print(Stamp() .. "|cff7fbfffRepose|r " .. msg) end

local function InitDB()
  ReposeDB = type(ReposeDB) == "table" and ReposeDB or {}
  local db = ReposeDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = type(v) == "table" and {} or v end
  end
  if not BAR_MODES[db.bar] then db.bar = "always" end
  ns.db = db
end

local function Rec()
  local guid = UnitGUID and UnitGUID("player")
  if type(guid) ~= "string" or not ns.db then return nil end
  local chars = ns.db.chars
  chars[guid] = type(chars[guid]) == "table" and chars[guid] or {}
  return chars[guid]
end

-- The Well Rested rank, or nil when the trait API can't say (SPEC viability: rank unknown, modelled as 0).
function ns.WellRestedRank()
  local CT, LC = C_Traits, Constants and Constants.LegacyConsts
  if not (CT and CT.GetConfigIDByTreeID and CT.GetNodeInfo and LC and LC.LEGACY_TREE_ADVENTURE_ID) then return nil end
  local ok, cfg = pcall(CT.GetConfigIDByTreeID, LC.LEGACY_TREE_ADVENTURE_ID)
  if not ok or type(cfg) ~= "number" then return nil end
  -- the node id is hard-coded (no constant): check that it still holds Well Rested before trusting it
  if CT.GetEntryInfo and CT.GetDefinitionInfo then
    local ok2, entry = pcall(CT.GetEntryInfo, cfg, WR_ENTRY)
    local def = ok2 and type(entry) == "table" and entry.definitionID
    local ok3, info = pcall(CT.GetDefinitionInfo, def or 0)
    if not (def and ok3 and type(info) == "table" and info.spellID == WR_SPELL) then return nil end
  end
  local ok4, node = pcall(CT.GetNodeInfo, cfg, WR_NODE)
  if not ok4 or type(node) ~= "table" then return nil end
  local rank = node.activeRank or node.ranksPurchased or node.currentRank
  return type(rank) == "number" and rank or nil
end

local function Num(v) return type(v) == "number" and v or nil end

-- The XP bar isn't ours to describe at max level or with XP switched off.
local function XPLive()
  if IsXPUserDisabled and IsXPUserDisabled() then return false end
  local GR = GameRulesUtil
  if GR and GR.IsPlayerAtEffectiveMaxLevel then
    local ok, at = pcall(GR.IsPlayerAtEffectiveMaxLevel)
    if ok and at then return false end
  end
  return true
end

local function Now() return (GetServerTime and GetServerTime()) or time() end

-- What the game says right now, as R.Read wants it.
local function Snapshot()
  return {
    t = Now(), pool = Num(GetXPExhaustion and GetXPExhaustion()) or 0, max = Num(UnitXPMax("player")) or 0,
    level = Num(UnitLevel("player")), resting = IsResting and IsResting() and true or false, rank = ns.WellRestedRank(),
  }
end

function ns.Read()
  if not XPLive() then return nil end
  local s = Snapshot()
  s.rec = Rec()
  return R.Read(s), s
end

----------------------------------------------------------------------------------------------------
-- Text
----------------------------------------------------------------------------------------------------
local function Pct(x) return format("%d%%", math.floor(x * 100 + 0.5)) end

function ns.BarText(r)
  if not r then return "" end
  if r.full then return format(L["Rested %s"], Pct(1)) end
  return format(L["Rested %s · full in %s"], Pct(r.pct), R.Duration(r.innSecs))
end

local function RateSource(n)
  if n > 0 then return format(L["measured from %d logouts"], n) end
  if n < 0 then return format(L["from %d inn logouts"], -n) end
  return L["model"]
end

-- The lines for the tooltip and /repose: { text, r, g, b }.
function ns.Lines(r)
  if not r then return { { L["Rested: nothing to show (max level or XP off)."], 0.7, 0.7, 0.7 } } end
  local out = {}
  local function Add(t, cr, cg, cb) out[#out + 1] = { t, cr or 1, cg or 1, cb or 1 } end
  Add(format(L["Rested pool: %.2f levels (%s XP) of %.2f%s (%s) · %s"], r.levels, BreakUpLargeNumbers(math.floor(r.pool)),
    r.capLevels, r.capSeen and "" or "?", BreakUpLargeNumbers(math.floor(r.cap)), Pct(r.pct)), 0.5, 0.75, 1)
  if r.rank then
    local b = math.floor((r.bonus - 1) * 100 + 0.5)
    Add(format(L["Well Rested: rank %d (+%d%% rate, +%d%% cap)"], r.rank, b, b))
  else
    Add(L["Well Rested: rank ? (modelled as none)"], 0.7, 0.7, 0.7)
  end
  if r.full then
    Add(L["Full: rested XP is at the cap."], 0.4, 1, 0.4)
  else
    Add(format(L["Full in %s at an inn · %s outside"], R.Duration(r.innSecs), R.Duration(r.outSecs)))
  end
  Add(format(L["%s · rate: %s · cap: %s"], r.resting and L["now resting"] or L["not resting"], RateSource(r.nInn),
    r.capSeen and L["seen"] or L["model"]), 0.7, 0.7, 0.7)
  return out
end

----------------------------------------------------------------------------------------------------
-- The XP bar (SPEC D-002): a child text and a tooltip post-hook on the bar instance
----------------------------------------------------------------------------------------------------
local hooked, texts = {}, {}

local function Refresh()
  local r = ns.Read()
  local text = ns.BarText(r)
  for bar, fs in pairs(texts) do
    fs:SetText(text)
    local mode = ns.db and ns.db.bar or "always"
    local over = bar.IsMouseOver and bar:IsMouseOver()
    fs:SetShown(r ~= nil and (mode == "always" or (mode == "hover" and over)))
  end
end
ns.Refresh = Refresh

local function OnTooltip(tick)
  local tip = (GetAppropriateTooltip and GetAppropriateTooltip()) or GameTooltip
  if not (tip and tip.IsShown and tip:IsShown()) then return end
  for _, l in ipairs(ns.Lines((ns.Read()))) do tip:AddLine(l[1], l[2], l[3], l[4]) end
  tip:Show()
end

local function Attach(bar)
  if hooked[bar] or not (bar and bar.ExhaustionTick and bar.ExhaustionTick.ExhaustionToolTipText) then return end
  hooked[bar] = true
  hooksecurefunc(bar.ExhaustionTick, "ExhaustionToolTipText", OnTooltip)
  local holder = CreateFrame("Frame", nil, bar)
  holder:SetAllPoints(bar)
  holder:SetFrameLevel((bar:GetFrameLevel() or 1) + 5)
  local fs = holder:CreateFontString(nil, "OVERLAY", "TextStatusBarText")
  fs:SetPoint("RIGHT", holder, "RIGHT", -6, 0)
  fs:SetJustifyH("RIGHT")
  texts[bar] = fs
  if bar.HookScript then
    bar:HookScript("OnEnter", Refresh)
    bar:HookScript("OnLeave", Refresh)
  end
end

function ns.FindBars()
  local enum = StatusTrackingBarInfo and StatusTrackingBarInfo.BarsEnum
  local idx = enum and enum.Experience
  if not idx then return end
  for _, name in ipairs({ "MainStatusTrackingBarContainer", "SecondaryStatusTrackingBarContainer" }) do
    local c = _G[name]
    local bar = c and type(c.bars) == "table" and c.bars[idx]
    if bar then Attach(bar) end
  end
end

----------------------------------------------------------------------------------------------------
-- Calibration (SPEC D-001): a sample at logout, a measurement at the next login
----------------------------------------------------------------------------------------------------
local loginPending -- the logout sample to measure against, until the login value settles

local function SaveLogout()
  local rec = Rec()
  if not rec or not XPLive() then return end
  local s = Snapshot()
  rec.last = { t = s.t, pool = s.pool, max = s.max, level = s.level, resting = s.resting, rank = s.rank }
end

local function MeasureLogin()
  local rec = Rec()
  local prev = loginPending
  loginPending = nil
  if not (rec and prev) or not XPLive() then return end
  local now = Snapshot()
  local what = R.Calibrate(rec, prev, now)
  if what == "cap" then
    Say(format(L["rested cap seen: %.2f levels at Well Rested rank %d."], rec.capSeen.levels, rec.capSeen.rank))
  end
  Refresh()
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local EVENTS = { "PLAYER_ENTERING_WORLD", "PLAYER_XP_UPDATE", "UPDATE_EXHAUSTION", "PLAYER_UPDATE_RESTING",
  "PLAYER_LEVEL_UP", "TRAIT_CONFIG_UPDATED", "PLAYER_LOGOUT" }

frame:SetScript("OnEvent", function(_, event, ...)
  if not ns.db then return end
  if event == "PLAYER_LOGOUT" then return SaveLogout() end
  if event == "PLAYER_ENTERING_WORLD" then
    local isLogin, isReload = ...
    ns.FindBars()
    if isLogin and not isReload then
      local rec = Rec()
      loginPending = rec and rec.last
      -- the pool after a long logout may arrive with a later UPDATE_EXHAUSTION: measure after it settles
      if loginPending and C_Timer and C_Timer.After then C_Timer.After(10, MeasureLogin) else MeasureLogin() end
    end
  elseif event == "UPDATE_EXHAUSTION" then
    ns.FindBars()
  end
  Refresh()
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  for _, e in ipairs(EVENTS) do frame:RegisterEvent(e) end
  ns.RegisterOrrery()
end)

----------------------------------------------------------------------------------------------------
-- Slash, compartment, Orrery (ADR 0003: set/run share the slash path)
----------------------------------------------------------------------------------------------------
function ns.Print()
  for _, l in ipairs(ns.Lines((ns.Read()))) do Say(l[1]) end
end

function ns.SetBar(mode)
  if not BAR_MODES[mode] then Say(L["usage: /repose bar always|hover|off"]) return end
  ns.db.bar = mode
  Say(format(L["bar text: %s"], mode))
  Refresh()
end

function ns.ResetCalibration()
  local rec = Rec()
  if rec then rec.rate, rec.capSeen = nil, nil end
  Say(L["calibration cleared for this character."])
  Refresh()
end

local function Samples()
  local rec = Rec() or {}
  local rate = rec.rate or {}
  for _, key in ipairs({ "inn", "out" }) do
    local list = rate[key] or {}
    local parts = {}
    for i, v in ipairs(list) do parts[i] = format("%.4f", v) end
    Say(format(L["%s: %d samples (levels per 8 h before Well Rested): %s"], key, #list,
      #parts > 0 and table.concat(parts, " ") or "-"))
  end
  local seen = rec.capSeen
  Say(seen and format(L["cap seen: %.2f levels at rank %d"], seen.levels, seen.rank) or L["cap seen: none yet"])
end

SLASH_REPOSE1 = "/repose"
SlashCmdList.REPOSE = function(msg)
  local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(%S*)")
  if cmd == "" then return ns.Print() end
  if cmd == "bar" then return ns.SetBar(arg) end
  if cmd == "samples" then return Samples() end
  if cmd == "reset" then return ns.ResetCalibration() end
  Say(L["usage: /repose [bar always|hover|off | samples | reset]"])
end

function Repose_OnCompartmentClick()
  SlashCmdList.REPOSE("")
end

function ns.RegisterOrrery()
  local ER = EventRegistry
  if not (ER and ER.TriggerEvent) then return end
  ER:TriggerEvent("Orrery.Register", {
    addon = addonName,
    options = {
      { type = "choice", label = L["Bar text"],
        values = { { "always", L["Always"] }, { "hover", L["On mouse-over"] }, { "off", L["Off"] } },
        get = function() return ns.db.bar end, set = function(v) ns.SetBar(v) end,
        tip = L["Rested % and time to full on the XP bar."] },
      { type = "action", label = L["Print rested status"], run = function() ns.Print() end },
      { type = "action", label = L["Reset calibration"], run = function() ns.ResetCalibration() end,
        tip = L["Forget this character's measured rates and cap."] },
    },
  })
end
