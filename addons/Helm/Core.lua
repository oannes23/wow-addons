-- Helm · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT). SPEC.md.
-- Controller play on the normal UI: override bindings onto the stock bar commands, trigger layers through the client's
-- modifier emulation, the gamepad UI's targeting and camera CVars as temp values, and a light legend.
-- Nothing Helm reads is secret (SPEC viability table).
local addonName, ns = ...
local L = ns.L

local pairs, ipairs, type, pcall, print, format, sort = pairs, ipairs, type, pcall, print, string.format, table.sort

local DEFAULTS = {
  version = 1,
  enabled = true,
  legend = "auto",
  locked = true,
  names = "xbox",
  scale = 1.25, -- legend size (SPEC D-007)
  targeting = true,
  camera = true,
  cursorclick = "rt", -- "cross": the pad cursor clicks with Cross while Helm is on (D-016)
}

local SIZES = { [100] = true, [125] = true, [150] = true, [175] = true, [200] = true }
local function Percent(scale) return math.floor((tonumber(scale) or 1) * 100 + 0.5) end

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

local function Say(msg) print(Stamp() .. "|cff66ccffHelm|r " .. msg) end
ns.Say = Say
ns.Say = Say

local function InitDB()
  HelmDB = type(HelmDB) == "table" and HelmDB or {}
  local db = HelmDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  db.map = type(db.map) == "table" and db.map or {}
  ns.db = db
  -- The map is per character (D-012): own spells differ by class. A character's first load seeds it from the old
  -- account-wide map, so changes made before 0.2.0 carry over.
  HelmCharDB = type(HelmCharDB) == "table" and HelmCharDB or {}
  local char = HelmCharDB
  if type(char.map) ~= "table" then
    char.map = {}
    for k, v in pairs(db.map) do char.map[k] = v end
  end
  ns.map = char.map
end

-- The gamepad UI is on (InputDeviceInterfaceStyle = Gamepad): Helm stands down (D-005). Feature-detected.
function ns.GamepadUI()
  local get = C_InputInterfaceStyle and C_InputInterfaceStyle.GetCurrentStyle
  local G = Enum and Enum.InputDeviceInterfaceType and Enum.InputDeviceInterfaceType.Gamepad
  if type(get) ~= "function" or G == nil then return false end
  local ok, style = pcall(get)
  return ok and style == G
end

function ns.Active()
  return ns.db ~= nil and ns.db.enabled == true and not ns.GamepadUI()
end

-- Re-apply bindings and CVars, then the legend. Says so when combat defers it.
function ns.Refresh(quiet)
  local applied = ns.Map.Apply()
  ns.Legend.Update()
  if not applied and not quiet then Say(L["In combat: the change applies when combat ends."]) end
  return applied
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
local H = {}
local wasGamepadUI

function H.PLAYER_ENTERING_WORLD()
  wasGamepadUI = ns.GamepadUI()
  ns.Refresh(true)
end

function H.PLAYER_REGEN_DISABLED()
  if ns.Edit.on then ns.Edit.Stop(L["Edit mode closed: combat started (pad keys can't change in combat)."]) end
end

function H.PLAYER_REGEN_ENABLED()
  if ns.Map.pending then
    ns.Refresh(true)
    Say(L["Applied the change that waited for combat to end."])
  end
end

-- One frame later, so Blizzard's own gamepad-UI setup or cleanup of the same CVars has run first (SPEC).
function H.INPUT_DEVICE_INTERFACE_TRANSITION()
  C_Timer.After(0, function()
    local now = ns.GamepadUI()
    ns.Refresh(true)
    if now ~= wasGamepadUI and ns.db.enabled then
      Say(now and L["Gamepad UI is on: Helm stands down until you turn it off."]
        or L["Gamepad UI is off: Helm is back on your bars."])
    end
    wasGamepadUI = now
  end)
end

function H.GAME_PAD_ACTIVE_CHANGED(isActive)
  ns.Legend.padActive = isActive == true
  ns.Legend.Update()
end

local function LegendRefresh() ns.Legend.Refresh() end
for _, e in ipairs({ "MODIFIER_STATE_CHANGED", "ACTIONBAR_SLOT_CHANGED", "ACTIONBAR_PAGE_CHANGED", "UPDATE_BONUS_ACTIONBAR",
    "UPDATE_OVERRIDE_ACTIONBAR", "UPDATE_VEHICLE_ACTIONBAR", "UPDATE_SHAPESHIFT_FORM" }) do
  H[e] = LegendRefresh
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, e, ...)
  local f = H[e]
  if f then f(...) end
end)

-- The trigger layers' watch (SPEC D-015, D-016). Owner: after Interact (loot, skinning) R2 stopped being Ctrl until
-- /reload, with the CVar intact and the pad cursor off. Every frame: when the pad cursor turns off, the emulation is
-- set again (Map.Kick). Every half second: a reset emulation CVar is put back; a trigger held a second while its
-- modifier isn't down gets a kick too, and is reported, with whether the kick already failed once.
local MOD = { PADLTRIGGER = { "Shift", IsShiftKeyDown }, PADRTRIGGER = { "Ctrl", IsControlKeyDown },
  PADLSHOULDER = { "Alt", IsAltKeyDown } }
local said, strikes, kicked, since, wasCursor = {}, {}, {}, 0, false
local function CursorOn() return IsGamePadCursorControlEnabled and IsGamePadCursorControlEnabled() == true end
function ns.Watch()
  if not ns.Active() then return end
  local cursor = CursorOn() and L["ON"] or L["off"]
  for _, d in ipairs(ns.Map.Guard()) do
    if not said[d[1]] then
      said[d[1]] = true
      Say(format(L["The game reset %s to %s (pad cursor %s); Helm put it back."], d[1], tostring(d[2]), cursor))
    end
  end
  local held = ns.Legend.Held() or {}
  for _, p in ipairs(ns.Map.EMULATE) do
    local key, m = p[2], MOD[p[2]]
    if m and held[key] and not m[2]() then
      strikes[key] = (strikes[key] or 0) + 1
      if strikes[key] >= 2 then -- held a full second: not just a tap
        strikes[key] = 0
        local again = kicked[key] -- this key was kicked already and is stuck again without working in between
        local sig = key .. cursor .. (again and "again" or "")
        if not said[sig] then
          said[sig] = true
          Say(format(L["%s is held but the game isn't treating it as %s: pad cursor %s, %s = %s, cursor left click = %s."],
            ns.Legend.Name(key), m[1], cursor, p[1], tostring(C_CVar.GetCVar(p[1])), tostring(C_CVar.GetCVar("GamePadCursorLeftClick")))
            .. " " .. (again and L["Re-applying didn't fix it: try /helm cursorclick cross, and tell the Helm dev."]
            or L["Helm re-applied the trigger settings: release and press it again."]))
        end
        kicked[key] = true
        ns.Map.Kick()
      end
    else
      strikes[key] = 0
      if m and held[key] then kicked[key] = nil end -- held and working: a later failure is a fresh one
    end
  end
end
events:SetScript("OnUpdate", function(_, elapsed)
  local c = CursorOn()
  if wasCursor and not c then ns.Map.Kick() end -- the cursor just closed: what /reload would fix (no-op when off)
  wasCursor = c
  since = since + (elapsed or 0)
  if since < 0.5 then return end
  since = 0
  ns.Watch()
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  for e in pairs(H) do events:RegisterEvent(e) end
  ns.RegisterOrrery()
end)

----------------------------------------------------------------------------------------------------
-- Slash
----------------------------------------------------------------------------------------------------
local function OnOff(v) return v and L["on"] or L["off"] end

local function Status()
  local n = 0
  for _ in pairs(ns.Map.Effective()) do n = n + 1 end
  local state
  if not ns.db.enabled then state = L["off"]
  elseif ns.GamepadUI() then state = L["standing down (gamepad UI is on)"]
  else state = format(L["on: %d pad keys mapped"], n) end
  Say(format(L["%s · legend %s (%d%%) · targeting %s · camera %s · names %s%s"], state, ns.db.legend,
    Percent(ns.db.scale), OnOff(ns.db.targeting), OnOff(ns.db.camera), ns.db.names, ns.Map.pending and L[" · waiting for combat to end"] or ""))
  Say(L["/helm on|off · legend auto|always|never · size 100|125|150|175|200 · lock|unlock · edit · snapshot · probe · set <KEY> <COMMAND|none|default> · list · reset · names xbox|ps · targeting on|off · camera on|off · cursorclick rt|cross"])
end

-- What the client really has for the pad's modifiers and cursor clicks, and the R2 layer's binding (SPEC D-011).
local function Probe()
  local G = C_CVar.GetCVar
  Say(format(L["probe · emulate shift %s · ctrl %s · alt %s · tap %s ms"], tostring(G("GamePadEmulateShift")),
    tostring(G("GamePadEmulateCtrl")), tostring(G("GamePadEmulateAlt")), tostring(G("GamePadEmulateTapWindowMs"))))
  local cursor = IsGamePadCursorControlEnabled and IsGamePadCursorControlEnabled()
  Say(format(L["probe · pad cursor %s · left click %s · right click %s"], cursor and L["ON"] or L["off"],
    tostring(G("GamePadCursorLeftClick")), tostring(G("GamePadCursorRightClick"))))
  Say(format(L["probe · CTRL-PAD1 -> %s · SHIFT-PAD1 -> %s"], tostring(GetBindingAction("CTRL-PAD1", true)),
    tostring(GetBindingAction("SHIFT-PAD1", true))))
  for name, r in pairs(ns.Map.rejected or {}) do
    Say(format(L["probe · REJECTED %s = %s (client has %s)%s"], name, r.want, tostring(r.now), r.err and (": " .. r.err) or ""))
  end
end

local LAYER_ORDER = { [""] = 1, ["SHIFT-"] = 2, ["CTRL-"] = 3, ["CTRL-SHIFT-"] = 4, ["ALT-"] = 5 }
local function List()
  local eff, keys = ns.Map.Effective(), {}
  for k in pairs(eff) do keys[#keys + 1] = k end
  local function split(k) local m, base = k:match("^(.-)(PAD%w+)$") return LAYER_ORDER[m] or 9, base end
  sort(keys, function(a, b)
    local la, ba = split(a)
    local lb, bb = split(b)
    if la ~= lb then return la < lb end
    return ba < bb
  end)
  for _, k in ipairs(keys) do
    local changed = ns.map[k] ~= nil and " *" or ""
    Say(format("%s = %s (%s)%s", k, eff[k], ns.Map.Label(eff[k]), changed))
  end
  for k, v in pairs(ns.map) do
    if v == "none" then Say(format(L["%s = none *"], k)) end
  end
end

local function Set(keyArg, cmdArg)
  local key = ns.Map.NormalizeKey(keyArg)
  if not key then
    Say(L["Not a pad key. Examples: PAD1, SHIFT-PADDUP, CTRL-SHIFT-PAD3, ALT-PADRSHOULDER, PADLSTICK."])
    return
  end
  local cmd = type(cmdArg) == "string" and cmdArg:upper() or ""
  local own = cmd:match("^SPELL:%d+$") or cmd:match("^ITEM:%d+$")
  if cmd == "" or not (own or cmd:match("^[%w_]+$")) then
    Say(L["Give a binding command (e.g. MULTIACTIONBAR4BUTTON1), spell:<id>, item:<id>, none, or default."])
    return
  end
  if cmd == "DEFAULT" then cmd = nil
  elseif cmd == "NONE" then cmd = "none"
  elseif not (own or cmd:match("^ACTIONBUTTON%d+$") or cmd:match("^MULTIACTIONBAR%dBUTTON%d+$") or _G["BINDING_NAME_" .. cmd]) then
    Say(format(L["%s isn't a binding command this client names; set anyway."], cmd))
  end
  ns.Store(key, cmd)
end

-- Every change to the map (slash, menu, drops) lands here: write, say the result, re-apply.
function ns.Store(key, cmd)
  ns.map[key] = cmd
  local eff = ns.Map.Effective()
  Say(format("%s = %s", key, eff[key] and (eff[key] .. " (" .. ns.Map.Label(eff[key]) .. ")") or L["none"]))
  ns.Refresh()
end

-- Copy what each pad key presses on the bars into Helm's own actions (D-012), so the bars can change freely.
local function Snapshot()
  local n, empty, kept = 0, 0, 0
  for key, cmd in pairs(ns.Map.Effective()) do
    local b = ns.Map.Button(cmd)
    local slot = type(b) == "table" and b.action or nil
    if type(slot) == "number" then
      local own = ns.Map.FromAction(slot)
      if own then ns.map[key], n = own, n + 1
      elseif not C_ActionBar.HasAction(slot) then ns.map[key], empty = "none", empty + 1
      else kept = kept + 1 end
    end
  end
  Say(format(L["Snapshot: %d pad keys now hold their own spell, item or macro; %d empty slots cleared; %d left on the bars (kinds Helm can't hold). Rearrange your bars freely: the pad keeps these."],
    n, empty, kept))
  ns.Refresh()
end

-- One path for the slash command and the Orrery menu (repo ADR 0003, rule 3).
local function Do(cmd, a, b)
  local db = ns.db
  if cmd == "" or cmd == "status" then return Status() end
  if cmd == "on" or cmd == "off" then
    db.enabled = cmd == "on"
    Say(db.enabled and L["On: pad keys mapped."] or L["Off: pad overrides and temp settings cleared."])
    return ns.Refresh()
  end
  if cmd == "legend" and (a == "auto" or a == "always" or a == "never") then
    db.legend = a
    return ns.Legend.Update()
  end
  if cmd == "lock" or cmd == "unlock" then
    db.locked = cmd == "lock"
    Say(db.locked and L["Legend locked."] or L["Legend unlocked: drag it, then /helm lock."])
    if not db.locked and not ns.Legend.ShouldShow() then db.legend = "always" end -- show it so it can be dragged
    return ns.Legend.Update()
  end
  if cmd == "set" then return Set(a, b) end
  if cmd == "edit" then return ns.Edit.Toggle() end
  if cmd == "probe" then return Probe() end
  if cmd == "snapshot" then return Snapshot() end
  if cmd == "list" then return List() end
  if cmd == "reset" then
    for k in pairs(ns.map) do ns.map[k] = nil end
    db.pos = nil
    ns.Legend.Reposition()
    Say(L["Map and legend position reset to the defaults."])
    return ns.Refresh()
  end
  if cmd == "size" and SIZES[tonumber(a) or 0] then
    db.scale = tonumber(a) / 100
    ns.Legend.Reposition()
    Say(format(L["Legend size %d%%."], tonumber(a)))
    return ns.Legend.Refresh()
  end
  if cmd == "names" and (a == "xbox" or a == "ps") then
    db.names = a
    return ns.Legend.Refresh()
  end
  if cmd == "cursorclick" and (a == "cross" or a == "rt") then
    db.cursorclick = a
    Say(a == "cross" and L["Pad cursor clicks with Cross while Helm is on (R2 stays a layer). Right click stays on R1."]
      or L["Pad cursor clicks with R2 (the game's default)."])
    return ns.Refresh()
  end
  if (cmd == "targeting" or cmd == "camera") and (a == "on" or a == "off") then
    db[cmd] = a == "on"
    return ns.Refresh()
  end
  Status()
end
ns.Do = Do -- edit mode's menu sets keys through this same path (ADR 0003 rule 3)

SLASH_HELM1 = "/helm"
SlashCmdList.HELM = function(msg)
  if not ns.db then return end
  Do((msg or ""):lower():match("^%s*(%S*)%s*(%S*)%s*(%S*)"))
end

-- Orrery's menu (repo ADR 0003): every row runs the same Do() as the slash command.
local function OrreryOptions()
  local db = ns.db
  return {
    { type = "toggle", label = L["Enabled"], get = function() return db.enabled end,
      set = function(v) Do(v and "on" or "off") end, tip = L["Off clears every pad override and temp setting."] },
    { type = "choice", label = L["Legend"], get = function() return db.legend end, set = function(v) Do("legend", v) end,
      values = { { "auto", L["When the pad is in use"] }, { "always", L["Always"] }, { "never", L["Never"] } } },
    { type = "toggle", label = L["Legend locked"], get = function() return db.locked end,
      set = function(v) Do(v and "lock" or "unlock") end },
    { type = "choice", label = L["Legend size"], get = function() return Percent(db.scale) end,
      set = function(v) Do("size", tostring(v)) end,
      values = { { 100, "100%" }, { 125, "125%" }, { 150, "150%" }, { 175, "175%" }, { 200, "200%" } } },
    { type = "choice", label = L["Button names"], get = function() return db.names end, set = function(v) Do("names", v) end,
      values = { { "xbox", L["Xbox"] }, { "ps", L["PlayStation"] } } },
    { type = "toggle", label = L["Gamepad targeting"], get = function() return db.targeting end,
      set = function(v) Do("targeting", v and "on" or "off") end,
      tip = L["The gamepad UI's soft targeting, as temporary settings."] },
    { type = "toggle", label = L["Gamepad camera"], get = function() return db.camera end,
      set = function(v) Do("camera", v and "on" or "off") end,
      tip = L["The gamepad UI's camera follow, as temporary settings."] },
    { type = "choice", label = L["Pad cursor click"], get = function() return db.cursorclick end,
      set = function(v) Do("cursorclick", v) end, values = { { "rt", L["R2 (game default)"] }, { "cross", L["Cross"] } },
      tip = L["If R2 stops working as a layer after looting or talking to NPCs, move the cursor's click to Cross."] },
    { type = "action", label = L["Edit buttons (drag & drop)"], run = function() Do("edit") end },
    { type = "action", label = L["Snapshot bars into Helm"], run = function() Do("snapshot") end,
      tip = L["Copies what each pad key presses on your bars into Helm (this character), so rearranging the bars no longer changes the pad."] },
    { type = "action", label = L["Print the key map"], run = function() Do("list") end },
    { type = "action", label = L["Reset map and legend position"], run = function() Do("reset") end },
  }
end

function ns.RegisterOrrery()
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() Do("") end })
end

function Helm_OnCompartmentClick()
  SlashCmdList.HELM("")
end
