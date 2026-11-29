-- Helm · the pad map (SPEC D-001 to D-003, D-012): override bindings onto the stock bar commands or onto Helm's own
-- spells, items and macros (per character), and the temp CVars.
-- Nothing here is secret; nothing is ever written to the bars or the saved key bindings.
local _, ns = ...
local L = ns.L

local pairs, ipairs, type, tonumber, pcall, next, tostring, select = pairs, ipairs, type, tonumber, pcall, next, tostring, select
local format = string.format

local Map = {}
ns.Map = Map

-- Legend order: the d-pad diamond, then the face diamond. PAD1 bottom, PAD2 right, PAD3 left, PAD4 top
-- (Blizzard_SharedXML/Shared/GamepadConstants.lua).
Map.DPAD = { "PADDUP", "PADDRIGHT", "PADDDOWN", "PADDLEFT" }
Map.FACE = { "PAD4", "PAD2", "PAD1", "PAD3" }
Map.SLOTS = { "PAD1", "PAD2", "PAD3", "PAD4", "PADDUP", "PADDRIGHT", "PADDDOWN", "PADDLEFT" } -- bar slot order
Map.EXTRA = { "PADLSTICK", "PADRSTICK", "PADLSHOULDER", "PADRSHOULDER", "PADLTRIGGER", "PADRTRIGGER", "PADBACK",
  "PADFORWARD" }
Map.LAYERS = { "", "SHIFT-", "CTRL-", "CTRL-SHIFT-", "ALT-" }
-- MULTIACTIONBARn -> bar frame (Blizzard_FrameXML/Bindings_Camelot.xml)
Map.BARS = { "MultiBarBottomLeft", "MultiBarBottomRight", "MultiBarRight", "MultiBarLeft", "MultiBar5", "MultiBar6",
  "MultiBar7" }

-- Face buttons as in Blizzard's gamepad conventions (SPEC D-009): bottom jumps, right cancels (Escape's cascade), left
-- interacts. Main bar #1-#5 on the top face button and the d-pad, #6 on R3, #7-#12 on the sticks with triggers.
local D = { PAD1 = "JUMP", PAD2 = "TOGGLEGAMEMENU", PAD3 = "INTERACTTARGET" }
for i, k in ipairs({ "PAD4", "PADDUP", "PADDRIGHT", "PADDDOWN", "PADDLEFT" }) do D[k] = "ACTIONBUTTON" .. i end
for layer, bar in pairs({ ["SHIFT-"] = 1, ["CTRL-"] = 2, ["CTRL-SHIFT-"] = 3 }) do
  for i, k in ipairs(Map.SLOTS) do D[layer .. k] = "MULTIACTIONBAR" .. bar .. "BUTTON" .. i end
end
D["ALT-PAD1"], D["ALT-PAD2"], D["ALT-PAD3"], D["ALT-PAD4"] = "ASSISTTARGET", "TARGETLASTTARGET", "FOCUSTARGET",
  "TARGETPARTYMEMBER4"
D["ALT-PADDUP"], D["ALT-PADDRIGHT"], D["ALT-PADDDOWN"], D["ALT-PADDLEFT"] = "TARGETSELF", "TARGETPARTYMEMBER1",
  "TARGETPARTYMEMBER2", "TARGETPARTYMEMBER3"
D["PADLSTICK"], D["PADRSTICK"] = "TOGGLEAUTORUN", "ACTIONBUTTON6"
D["PADRSHOULDER"], D["PADLSHOULDER"], D["ALT-PADRSHOULDER"] = "TARGETNEARESTENEMY", "TARGETNEARESTFRIEND",
  "TARGETPREVIOUSENEMY"
D["PADFORWARD"], D["PADBACK"], D["SHIFT-PADBACK"] = "TOGGLEGAMEMENU", "OPENALLBAGS", "TOGGLEWORLDMAP"
D["SHIFT-PADLSTICK"], D["SHIFT-PADRSTICK"] = "ACTIONBUTTON8", "ACTIONBUTTON9"
D["CTRL-PADLSTICK"], D["CTRL-PADRSTICK"] = "ACTIONBUTTON10", "ACTIONBUTTON11"
D["CTRL-SHIFT-PADLSTICK"], D["CTRL-SHIFT-PADRSTICK"] = "ACTIONBUTTON12", "ACTIONBUTTON7"
Map.DEFAULT = D

-- Temp CVars (D-002, D-003). Emulation: LT = Shift, RT = Ctrl, LB = Alt. Targeting and camera: the gamepad UI's
-- values (Blizzard_Gamepad/Core.lua SetupCVarsForInputMode), without SoftTargetForce (see D-003).
Map.EMULATE = { { "GamePadEmulateShift", "PADLTRIGGER" }, { "GamePadEmulateCtrl", "PADRTRIGGER" },
  { "GamePadEmulateAlt", "PADLSHOULDER" } }
Map.TARGETING = {
  { "SoftTargetEnemy", "1" }, { "SoftTargetFriend", "0" }, { "SoftTargetIconEnemy", "0" }, { "SoftTargetIconFriend", "0" },
  { "SoftTargetWithLocked", "1" }, { "SoftTargetMatchLocked", "1" }, { "SoftTargetIconInteract", "1" },
  { "SoftTargetNameplateEnemy", "0" }, { "SoftTargetNameplateInteract", "0" }, { "SoftTargetTooltipEnemy", "0" },
  { "SoftTargetTooltipFriend", "0" }, { "SoftTargetInteract", "1" }, { "SoftTargetInteractRange", "20" },
  { "SoftTargetIconGameObject", "1" }, { "SoftTargetEnemyArc", "1" }, { "SoftTargetFriendArc", "2" },
  { "SoftTargetInteractArc", "1" }, { "SoftTargetNameplateSize", "20" }, { "TargetAutoEnemy", "1" },
  { "TargetAutoFriend", "1" }, { "TargetEnemyAttacker", "1" }, { "TargetAutoLock", "1" },
}
Map.CAMERA = {
  { "CameraFollowYawSpeed", "1.0" }, { "CameraFollowPitchSpeed", "0.5" }, { "CameraFollowPitchStrength", "1.0" },
  { "CameraFollowPitchDeadZone", "0.0" }, { "CameraReduceUnexpectedMovement", "0" }, { "CameraKeepCharacterCentered", "1" },
}

----------------------------------------------------------------------------------------------------
-- Keys
----------------------------------------------------------------------------------------------------
local PADKEY = {}
for _, k in ipairs(Map.SLOTS) do PADKEY[k] = true end
for _, k in ipairs(Map.EXTRA) do PADKEY[k] = true end

-- "shift-ctrl-pad1" -> "CTRL-SHIFT-PAD1" (the client's ALT-CTRL-SHIFT order); nil if it isn't a pad key.
function Map.NormalizeKey(s)
  if type(s) ~= "string" then return nil end
  s = s:upper()
  local mods, base = {}, s
  while true do
    local m, rest = base:match("^(%u+)%-(.+)$")
    if not m or not (m == "ALT" or m == "CTRL" or m == "SHIFT") then break end
    mods[m], base = true, rest
  end
  if not PADKEY[base] then return nil end
  return (mods.ALT and "ALT-" or "") .. (mods.CTRL and "CTRL-" or "") .. (mods.SHIFT and "SHIFT-" or "") .. base
end

-- The map in force: the defaults with this character's changes ("none" unbinds a default).
function Map.Effective()
  local out, changes = {}, ns.map or {}
  for k, v in pairs(Map.DEFAULT) do out[k] = v end
  for k, v in pairs(changes) do
    if v == "none" then out[k] = nil else out[k] = v end
  end
  return out
end

-- The held layer, from the modifier state the emulation produces.
function Map.Layer()
  local s, c, a = IsShiftKeyDown(), IsControlKeyDown(), IsAltKeyDown()
  if a then return "ALT-" end
  if s and c then return "CTRL-SHIFT-" end
  if c then return "CTRL-" end
  if s then return "SHIFT-" end
  return ""
end

----------------------------------------------------------------------------------------------------
-- Commands -> what the legend shows
----------------------------------------------------------------------------------------------------
local BARLABEL = { L["Bottom-left"], L["Bottom-right"], L["Right"], L["Left"], L["Bar 5"], L["Bar 6"], L["Bar 7"] }
Map.BARLABEL = BARLABEL
local LABEL = {
  JUMP = L["Jump"], TOGGLEAUTORUN = L["Autorun"], INTERACTTARGET = L["Interact"], TARGETNEARESTENEMY = L["Next enemy"],
  TARGETPREVIOUSENEMY = L["Prev enemy"], TARGETNEARESTFRIEND = L["Next friend"], TARGETPREVIOUSFRIEND = L["Prev friend"],
  TARGETSELF = L["Self"], ASSISTTARGET = L["Assist"], TARGETLASTTARGET = L["Last target"], FOCUSTARGET = L["Set focus"],
  TARGETFOCUS = L["Focus"], TOGGLEGAMEMENU = L["Cancel"], STOPCASTING = L["Stop casting"], OPENALLBAGS = L["Bags"], TOGGLEWORLDMAP = L["Map"],
}

----------------------------------------------------------------------------------------------------
-- Helm's own actions (D-012): "SPELL:<id>", "ITEM:<id>", "MACRO:<name>". Bound directly; no bar slot involved.
----------------------------------------------------------------------------------------------------
function Map.Own(cmd)
  if type(cmd) ~= "string" then return nil end
  local kind, v = cmd:match("^(%u+):(.+)$")
  if kind == "SPELL" or kind == "ITEM" then
    v = tonumber(v)
    if v then return kind, v end
  elseif kind == "MACRO" then
    return kind, v
  end
  return nil
end

local function Encode(kind, id)
  if (kind == "spell" or kind == "summonmount" or kind == "mount") and id then
    if kind ~= "spell" then id = select(2, C_MountJournal.GetMountInfoByID(id)) end -- mount -> its summon spell
    return id and ("SPELL:" .. id) or nil
  end
  if kind == "item" and id then return "ITEM:" .. id end
  return nil
end

-- What's on the cursor, as an own action; nil for anything Helm can't bind (pet actions, money, ...).
function Map.FromCursor()
  local kind, a, _, spellID = GetCursorInfo()
  if kind == "spell" then return Encode("spell", spellID) end -- a is the spellbook slot (ClickBindingUI.lua)
  if kind == "macro" then
    local name = a and GetMacroInfo(a)
    return name and ("MACRO:" .. name) or nil
  end
  return Encode(kind, a)
end

-- What a bar slot holds, as an own action (for drag-off and snapshot); nil when empty or not bindable.
function Map.FromAction(slot)
  if type(slot) ~= "number" or not C_ActionBar.HasAction(slot) then return nil end
  local kind, id = GetActionInfo(slot)
  if kind == "macro" then
    local name = C_ActionBar.GetActionText(slot) or (id and GetMacroInfo(id))
    return name and ("MACRO:" .. name) or nil
  end
  return Encode(kind, id)
end

-- Put a copy of an own action on the cursor (the spellbook/bag/macro pickups: nothing is taken off a bar).
function Map.PickupCopy(cmd)
  local kind, id = Map.Own(cmd)
  if kind == "SPELL" then C_Spell.PickupSpell(id)
  elseif kind == "ITEM" then C_Item.PickupItem(id)
  elseif kind == "MACRO" then PickupMacro(id) end
  return kind ~= nil
end

local function OwnName(kind, id)
  if kind == "SPELL" then return C_Spell.GetSpellName(id) end
  if kind == "ITEM" then return C_Item.GetItemNameByID(id) end
  return id
end

local function OwnIcon(kind, id)
  if kind == "SPELL" then return C_Spell.GetSpellTexture(id) end
  if kind == "ITEM" then return C_Item.GetItemIconByID(id) end
  return select(2, GetMacroInfo(id))
end

function Map.Label(cmd)
  if type(cmd) ~= "string" then return "" end
  local kind, id = Map.Own(cmd)
  if kind then return OwnName(kind, id) or cmd end
  local n = cmd:match("^ACTIONBUTTON(%d+)$")
  if n then return format(L["Bar 1 #%s"], n) end
  local b, i = cmd:match("^MULTIACTIONBAR(%d)BUTTON(%d+)$")
  if b and BARLABEL[tonumber(b)] then return BARLABEL[tonumber(b)] .. " #" .. i end
  local p = cmd:match("^TARGETPARTYMEMBER(%d)$")
  if p then return format(L["Party %s"], p) end
  return LABEL[cmd] or _G["BINDING_NAME_" .. cmd] or cmd
end

-- The action button a bar command presses, and its bar frame (nil for non-bar commands).
function Map.Button(cmd)
  if type(cmd) ~= "string" then return nil end
  local n = cmd:match("^ACTIONBUTTON(%d+)$")
  if n then
    n = tonumber(n)
    local b
    if type(GetActionButtonForID) == "function" then -- follows override and vehicle bars (ActionButton.lua)
      local ok, r = pcall(GetActionButtonForID, n)
      if ok then b = r end
    end
    return b or _G["ActionButton" .. n], nil
  end
  local bar, i = cmd:match("^MULTIACTIONBAR(%d)BUTTON(%d+)$")
  if not bar then return nil end
  local name = Map.BARS[tonumber(bar)]
  local f = name and _G[name]
  local b = type(f) == "table" and type(f.actionButtons) == "table" and f.actionButtons[tonumber(i)] or nil
  return b or (name and _G[name .. "Button" .. i]), f
end

-- { icon = fileID or nil, text = label or nil, dim = bool } for one slot of the legend.
function Map.Describe(cmd)
  if not cmd then return { text = "", dim = true } end
  local kind, id = Map.Own(cmd)
  if kind then
    local icon = OwnIcon(kind, id)
    local text
    if not icon then text = Map.Label(cmd) end
    return { icon = icon, text = text, dim = false }
  end
  local b, bar = Map.Button(cmd)
  if not b then return { text = Map.Label(cmd) } end
  local slot = type(b) == "table" and b.action or nil
  local hidden = type(bar) == "table" and type(bar.IsShown) == "function" and not bar:IsShown()
  if type(slot) ~= "number" then return { text = Map.Label(cmd), dim = true } end
  local okH, has = pcall(C_ActionBar.HasAction, slot)
  if not (okH and has) then return { text = "", dim = true } end
  local okT, tex = pcall(C_ActionBar.GetActionTexture, slot)
  local icon = okT and tex or nil
  -- The label only when there is no icon (not `icon and nil or label`, which is always the label: Lua `and/or` trap).
  local text
  if not icon then text = Map.Label(cmd) end
  return { icon = icon, text = text, dim = hidden and true or false }
end

----------------------------------------------------------------------------------------------------
-- Live state of a key's action for the legend (SPEC D-013): "ok", "dark" (can't be used now: unusable, out of range,
-- no valid target) or "power" (not enough mana/rage/energy), and its count. Usability, range and unit checks aren't
-- secret; the display counts are (SecretWhenCooldownsRestricted), so the count is only ever handed to SetText.
----------------------------------------------------------------------------------------------------
-- The unit the action would land on. A harmful-only spell goes to an attackable hard target, else the soft enemy,
-- as Blizzard's gamepad targeting casts (Blizzard_GamepadTargeting/TargetLogic.lua:93 [SRC]). Anything else: the target.
local function HarmfulOnly(spell)
  return spell ~= nil and C_Spell.IsSpellHarmful(spell) and not C_Spell.IsSpellHelpful(spell)
end

local function Unit(spell)
  if HarmfulOnly(spell) then
    if UnitExists("target") and UnitCanAttack("player", "target") then return "target" end
    if UnitExists("softenemy") then return "softenemy" end
    return nil
  end
  return UnitExists("target") and "target" or nil
end

function Map.State(cmd)
  local kind, id = Map.Own(cmd)
  local usable, noPower, ranged, count, spell, slot
  if kind == "SPELL" then
    spell = id
    usable, noPower = C_Spell.IsSpellUsable(id)
    ranged = C_Spell.SpellHasRange(id)
    count = C_Spell.GetSpellDisplayCount(id) -- reagent uses or charges; may be secret
  elseif kind == "ITEM" then
    usable, noPower = C_Item.IsUsableItem(id)
    ranged = C_Item.ItemHasRange(id)
    local n = C_Item.GetItemCount(id, false, true) or 0 -- bags, with charges ("uses")
    if n > 1 or C_Item.IsConsumableItem(id) then count = tostring(n) end
    if n == 0 then usable = false end
  elseif kind == "MACRO" then
    return "ok", nil
  else
    local b = Map.Button(cmd)
    slot = type(b) == "table" and b.action or nil
    if type(slot) ~= "number" or not C_ActionBar.HasAction(slot) then return "ok", nil end
    usable, noPower = C_ActionBar.IsUsableAction(slot)
    ranged = C_ActionBar.HasRangeRequirements(slot)
    count = C_ActionBar.GetActionDisplayCount(slot) -- "" for actions without a count; may be secret
    local t, aid = GetActionInfo(slot)
    if t == "spell" then spell = aid end
  end
  if not usable then return noPower and "power" or "dark", count end
  if ranged then
    local unit = Unit(spell)
    if not unit then
      if HarmfulOnly(spell) then return "dark", count end -- nothing to hit
    else
      local r
      if kind == "SPELL" then r = C_Spell.IsSpellInRange(id, unit)
      elseif kind == "ITEM" then
        local ok, v = pcall(C_Item.IsItemInRange, id, unit) -- may be restricted for hostile units in combat
        if ok then r = v end -- an error leaves r nil: lit
      else r = C_ActionBar.IsActionInRange(slot, unit) end
      if r == false then return "dark", count end -- nil = no range check applies: leave it lit
    end
  end
  return "ok", count
end

-- Put a key's cooldown on a Cooldown frame (SPEC D-014). Spells and bar slots: Duration objects, the secret-safe path
-- (timings are secret in combat); the frame is told, Helm never reads the numbers. Items: plain numbers (not secret).
function Map.Cooldown(cmd, cd)
  local kind, id = Map.Own(cmd)
  local dur
  if kind == "SPELL" then
    dur = C_Spell.GetSpellCooldownDuration(id)
  elseif kind == "ITEM" then
    local start, duration, enable = C_Item.GetItemCooldown(id)
    if enable and (duration or 0) > 0 then cd:SetCooldown(start, duration) else cd:Clear() end
    return
  elseif not kind then
    local b = Map.Button(cmd)
    local slot = type(b) == "table" and b.action or nil
    if type(slot) == "number" and C_ActionBar.HasAction(slot) then dur = C_ActionBar.GetActionCooldownDuration(slot) end
  end
  if dur then cd:SetCooldownFromDurationObject(dur, true) else cd:Clear() end -- true: clears when it's zero
end

----------------------------------------------------------------------------------------------------
-- Apply (out of combat only: override bindings are protected in combat)
----------------------------------------------------------------------------------------------------
local owner = CreateFrame("Frame")
local temp = {} -- CVar name -> true while Helm holds a temp value for it

local function WantedCVars()
  local want = {}
  if not ns.Active() then return want end
  for _, p in ipairs(Map.EMULATE) do want[p[1]] = p[2] end
  -- Opt-in (D-016): the pad cursor's left click on Cross instead of R2, so cursor mode never claims the R2 layer.
  if ns.db.cursorclick == "cross" then want.GamePadCursorLeftClick = "PAD1" end
  if ns.db.targeting then for _, p in ipairs(Map.TARGETING) do want[p[1]] = p[2] end end
  if ns.db.camera then for _, p in ipairs(Map.CAMERA) do want[p[1]] = p[2] end end
  return want
end

function Map.TempCVars() return temp end

-- Set the emulation CVars again, through a different value, so the client re-runs its setup for them (SPEC D-016):
-- what /reload does. The owner's probe showed the CVar intact while R2 had stopped being Ctrl.
function Map.Kick()
  for _, p in ipairs(Map.EMULATE) do
    if temp[p[1]] then
      pcall(C_CVar.SetTempCVar, p[1], "none")
      pcall(C_CVar.SetTempCVar, p[1], p[2])
    end
  end
end

-- Put Helm's modifier emulation back if something reset it (SPEC D-015): returns { { name, was } } for what drifted.
function Map.Guard()
  local drift = {}
  for _, p in ipairs(Map.EMULATE) do -- only what Helm holds: nothing once Helm is off (Apply removed them)
    local name, v = p[1], p[2]
    if temp[name] then
      local now = C_CVar.GetCVar(name)
      if now ~= v then
        drift[#drift + 1] = { name, now }
        pcall(C_CVar.SetTempCVar, name, v)
      end
    end
  end
  return drift
end

-- Rebuild every override and temp CVar from the settings. False when combat deferred it (applied on regen).
function Map.Apply()
  if InCombatLockdown() then
    Map.pending = true
    return false
  end
  Map.pending = false
  local want = WantedCVars()
  for name in pairs(temp) do
    if not want[name] then
      pcall(C_CVar.RemoveTempCVar, name)
      temp[name] = nil
    end
  end
  Map.rejected = {}
  for name, v in pairs(want) do
    local ok, err = pcall(C_CVar.SetTempCVar, name, v)
    if ok then temp[name] = true end
    -- Read back: a client that refuses a value must not fail silently (SPEC D-011).
    local now = C_CVar.GetCVar(name)
    if now ~= v then Map.rejected[name] = { want = v, now = now, err = not ok and tostring(err) or nil } end
  end
  local layersHit = false
  for _, p in ipairs(Map.EMULATE) do if Map.rejected[p[1]] then layersHit = true end end
  if layersHit and not Map.warned and ns.Say then
    Map.warned = true
    ns.Say(L["The client refused some pad settings, so a trigger layer may not work. /helm probe shows which."])
  end
  ClearOverrideBindings(owner)
  if ns.Active() then
    for key, cmd in pairs(Map.Effective()) do
      local kind, id = Map.Own(cmd)
      if not kind then
        SetOverrideBinding(owner, false, key, cmd)
      elseif kind == "SPELL" then
        local name = C_Spell.GetSpellName(id) -- bound by name, as the restricted SetBindingSpell takes it
        if name then SetOverrideBindingSpell(owner, false, key, name) end
      elseif kind == "ITEM" then
        SetOverrideBindingItem(owner, false, key, "item:" .. id)
      else
        SetOverrideBindingMacro(owner, false, key, id)
      end
    end
  end
  return true
end
