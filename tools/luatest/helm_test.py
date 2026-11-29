"""Offline harness for Helm (addons/Helm/SPEC.md): override bindings, temp CVars, combat deferral, gamepad-UI stand-down,
the legend.

  uv run --no-project --with lupa python tools/luatest/helm_test.py
"""
import re
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Helm"

MOCK = r"""
printed, forbidden, timers = {}, {}, {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
-- Bindings: overrides only. Saving or rebinding the owner's own keys is forbidden (D-001).
OVERRIDES, combat = {}, false
function SetOverrideBinding(owner, prio, key, cmd)
  if combat then error("blocked: SetOverrideBinding in combat") end
  OVERRIDES[key] = cmd
end
function ClearOverrideBindings(owner)
  if combat then error("blocked: ClearOverrideBindings in combat") end
  for k in pairs(OVERRIDES) do OVERRIDES[k] = nil end
end
function InCombatLockdown() return combat end
function SetOverrideBindingSpell(owner, prio, key, name)
  if combat then error("blocked in combat") end assert(type(name) == "string") OVERRIDES[key] = "SPELL " .. name
end
function SetOverrideBindingItem(owner, prio, key, item)
  if combat then error("blocked in combat") end assert(type(item) == "string") OVERRIDES[key] = "ITEM " .. item
end
function SetOverrideBindingMacro(owner, prio, key, m)
  if combat then error("blocked in combat") end assert(type(m) == "string") OVERRIDES[key] = "MACRO " .. m
end
-- D-012: the owner's action bars are never written either.
for _, n in ipairs({ "SetBinding", "SetBindingClick", "SetBindingSpell", "SetBindingMacro", "SaveBindings", "SetCVar",
    "PlaceAction", "PickupAction" }) do
  _G[n] = function() forbidden[#forbidden + 1] = n end
end
function IsGamePadCursorControlEnabled() return CURSORMODE == true end
function GetBindingAction(key, override) return override and OVERRIDES[key] or "" end
IGNORED, SETS = {}, {}
TEMP, MISSING = {}, { CameraReduceUnexpectedMovement = true } -- a CVar this build lacks: skipped, not fatal
C_CVar = {
  SetTempCVar = function(n, v) if MISSING[n] then error("invalid cvar") end assert(type(v) == "string")
    SETS[#SETS + 1] = n .. "=" .. v
    if not IGNORED[n] then TEMP[n] = v end end, -- IGNORED: accepted without error, value unchanged
  RemoveTempCVar = function(n) TEMP[n] = nil end,
  GetCVar = function(n) return TEMP[n] end,
  SetCVar = function() forbidden[#forbidden + 1] = "C_CVar.SetCVar" end,
}
MODS = { shift = false, ctrl = false, alt = false }
function IsShiftKeyDown() return MODS.shift end
function IsControlKeyDown() return MODS.ctrl end
function IsAltKeyDown() return MODS.alt end
Enum = { InputDeviceInterfaceType = { Mkb = 0, Gamepad = 1 } }
STYLE = 0
C_InputInterfaceStyle = { GetCurrentStyle = function() return STYLE end }
C_Timer = { After = function(_, f) timers[#timers + 1] = f end }
function runTimers() local t = timers timers = {} for _, f in ipairs(t) do f() end end
-- Action bars: slot = 100 * bar + i; slot 999 empty; texture = 5000 + slot.
C_ActionBar = {
  HasAction = function(s) return s ~= 999 end,
  GetActionTexture = function(s) return 5000 + s end,
  GetActionText = function(s) if s == 2 then return "Heal me" end end,
  IsUsableAction = function(s) local t = st(ACT, s) return t.usable == true, t.power == true end,
  HasRangeRequirements = function(s) return st(ACT, s).range == true end,
  GetActionDisplayCount = function(s) return st(ACT, s).count or "" end,
  IsActionInRange = function(s, u) local r = st(ACT, s).inrange return r and r[u] end,
  GetActionCooldownDuration = function(s) return st(ACT, s).dur end,
}
-- What the bars hold: slot 2 a macro, 3 an item, 4 a flyout (not bindable), 5 a mount, the rest spell 1000 + slot.
function GetActionInfo(s)
  if s == 2 then return "macro", 1 end
  if s == 3 then return "item", 6948 end
  if s == 4 then return "flyout", 9 end
  if s == 5 then return "summonmount", 77 end
  return "spell", 1000 + s
end
-- Live state (D-013). SP[id] / ACT[slot] = { usable, power, range, harmful, helpful, inrange = { unit = bool }, count }.
SP, ACT, UNITS, ITEMS = {}, {}, {}, {} -- UNITS[unit] = { attack = bool }; ITEMS[id] = { n, consumable, range, inrange }
function st(t, k) return t[k] or { usable = true } end
-- A secret: any compare, concat, length or index errors (secret-values.md: "cannot inspect").
local function boom() error("secret inspected") end
SECRET = setmetatable({}, { __eq = boom, __lt = boom, __le = boom, __concat = boom, __len = boom, __index = boom,
  __tostring = boom })
function UnitExists(u) return UNITS[u] ~= nil end
function UnitCanAttack(_, u) return UNITS[u] ~= nil and UNITS[u].attack == true end
C_Spell = {
  IsSpellUsable = function(id) local t = st(SP, id) return t.usable == true, t.power == true end,
  SpellHasRange = function(id) return st(SP, id).range == true end,
  GetSpellDisplayCount = function(id) return st(SP, id).count or "" end,
  IsSpellHarmful = function(id) return st(SP, id).harmful == true end,
  IsSpellHelpful = function(id) return st(SP, id).helpful == true end,
  IsSpellInRange = function(id, u) local r = st(SP, id).inrange return r and r[u] end,
  GetSpellCooldownDuration = function(id) return st(SP, id).dur end,
  GetSpellName = function(id) if id ~= 404 then return "Spell" .. id end end,
  GetSpellTexture = function(id) return 7000 + id end,
  PickupSpell = function(id) CURSOR = { "spell", 3, "spell", id } end,
}
C_Item = {
  GetItemNameByID = function(id) return "Item" .. id end,
  GetItemIconByID = function(id) return 8000 + id end,
  PickupItem = function(id) CURSOR = { "item", id } end,
  IsUsableItem = function(id) return (ITEMS[id] or {}).unusable ~= true, false end, -- may say usable at 0 [INFER]
  ItemHasRange = function(id) return (ITEMS[id] or {}).range == true end,
  GetItemCount = function(id, bank, uses) assert(uses == true) return (ITEMS[id] or { n = 1 }).n end,
  IsConsumableItem = function(id) return (ITEMS[id] or {}).consumable == true end,
  GetItemCooldown = function(id) local c = (ITEMS[id] or {}).cd if c then return c[1], c[2], true end return 0, 0, true end,
  IsItemInRange = function(id, u) if IN_COMBAT_ITEM_RANGE_BLOCKED then error("restricted") end
    local r = (ITEMS[id] or {}).inrange return r and r[u] end,
}
function GetMacroInfo(m) if m == 1 or m == "Heal me" then return "Heal me", 9001, "/cast Heal" end end
function PickupMacro(m) CURSOR = { "macro", 1 } end
C_MountJournal = { GetMountInfoByID = function(id) return "Mount" .. id, 4000 + id, 6000 + id end }
BINDING_NAME_JUMP = "Jump"
-- Frames
local function region()
  local r = { shown = true, alpha = 1 }
  function r:SetSize() end function r:SetPoint() end function r:ClearAllPoints() end function r:SetAllPoints() end
  function r:SetColorTexture() end function r:SetWidth() end function r:SetFrameStrata() end function r:SetClampedToScreen() end
  function r:SetMovable() end function r:RegisterForDrag() end function r:EnableMouse(v) self.mouse = v end
  function r:SetTexture(t) self.tex = t end
  function r:SetVertexColor(r_, g, b) self.color = { r_, g, b } end function r:SetDesaturated(d) self.desat = d end
  function r:SetFrameLevel(l) self.level = l end function r:GetFrameLevel() return self.level or 1 end
  function r:SetCooldown(st, d) self.cdv = { "time", st, d } end function r:Clear() self.cdv = nil end
  function r:SetCooldownFromDurationObject(d, clear) assert(clear == true) self.cdv = { "dur", d } end function r:SetText(t) self.txt = t end
  function r:SetSpacing() end function r:SetHeight(h) self.height = h end function r:SetScale(v) self.scale = v end
  function r:SetAtlas(a) self.atlas = a end function r:SetBlendMode() end function r:SetJustifyH() end
  function r:GetStringHeight() local n = 0 for _ in tostring(self.txt or ""):gmatch("[^\n]+") do n = n + 1 end return n * 14 end
  function r:Show() self.shown = true end function r:Hide() self.shown = false end
  function r:IsShown() return self.shown end function r:SetAlpha(a) self.alpha = a end
  function r:GetPoint() return "BOTTOM", nil, "BOTTOM", 10, 20 end
  function r:StartMoving() end function r:StopMovingOrSizing() end
  function r:CreateTexture() return region() end function r:CreateFontString() return region() end
  function r:SetScript(e, f) self.scripts = self.scripts or {} self.scripts[e] = f end
  function r:RegisterEvent(e) EVENTS[e] = self end
  return r
end
EVENTS = {}
function CreateFrame() return region() end
UIParent = region()
function fire(e, ...) local f = EVENTS[e] if f then f.scripts.OnEvent(f, e, ...) end end
for i = 1, 12 do _G["ActionButton" .. i] = { action = i } end
function GetActionButtonForID(id) return _G["ActionButton" .. id] end
for n, name in ipairs({ "MultiBarBottomLeft", "MultiBarBottomRight", "MultiBarRight", "MultiBarLeft" }) do
  local bar = region()
  bar.actionButtons = {}
  for i = 1, 12 do bar.actionButtons[i] = { action = 100 * n + i } end
  _G[name] = bar
end
local loaded
EventUtil = { ContinueOnAddOnLoaded = function(_, f) loaded = f end }
function boot() loaded() fire("PLAYER_ENTERING_WORLD", true, false) end
SlashCmdList = {}
REG = {}
-- Edit mode (D-010): cursor, action placement, menus, tooltip.
CURSOR = nil -- { GetCursorInfo() returns }
function GetCursorInfo() if CURSOR then return unpack(CURSOR) end end
function ClearCursor() CURSOR = nil end
MenuResponse = { Open = 1, Refresh = 2, Close = 3, CloseAll = 4 }
local function desc(kind, text)
  local d = { kind = kind, text = text, kids = {} }
  local function add(c) d.kids[#d.kids + 1] = c return c end
  function d:CreateTitle(t) return add(desc("title", t)) end
  function d:CreateDivider() return add(desc("divider")) end
  function d:CreateButton(t, cb) local c = add(desc("button", t)) c.callback = cb return c end
  function d:CreateRadio(t, is, set) local c = add(desc("radio", t)) c.isSelected, c.setSelected = is, set return c end
  function d:AddInitializer(f) self.init = f end
  return d
end
MENUS = {}
MenuUtil = { CreateContextMenu = function(owner, gen) local root = desc("root") gen(owner, root) MENUS[#MENUS + 1] = root return root end }
TIP = {}
GameTooltip = { SetOwner = function() TIP = {} end, Show = function() TIP.shown = true end, Hide = function() TIP.shown = false end }
function GameTooltip_SetTitle(_, t) TIP[#TIP + 1] = t end
function GameTooltip_AddNormalLine(_, t) TIP[#TIP + 1] = t end
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
"""


def runtime(sv=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if sv:
        rt.execute(sv)
    ns = rt.table()
    toc = (ROOT / "Helm_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("Helm", ns)
    g = rt.globals()
    g.boot()
    return rt, g, ns


def ov(g):
    return dict(g.OVERRIDES.items())


def temp(g):
    return dict(g.TEMP.items())


def out(g, since=0):
    return "\n".join(list(g.printed.values())[since:])


def slash(g, msg):
    g.SlashCmdList.HELM(msg)


def test_boot_maps_bars_and_sets_temp_cvars():
    rt, g, ns = runtime()
    o = ov(g)
    assert len(o) == len(dict(ns.Map.DEFAULT.items())) == 54, len(o)
    assert o["PAD1"] == "JUMP" and o["PAD2"] == "TOGGLEGAMEMENU" and o["PAD3"] == "INTERACTTARGET"   # D-009
    assert o["PAD4"] == "ACTIONBUTTON1" and o["PADDLEFT"] == "ACTIONBUTTON5" and o["PADRSTICK"] == "ACTIONBUTTON6"
    assert o["CTRL-SHIFT-PADRSTICK"] == "ACTIONBUTTON7"
    bar1 = sorted(int(v[12:]) for v in o.values() if v.startswith("ACTIONBUTTON"))
    assert bar1 == list(range(1, 13)), bar1                                # every main-bar slot still reachable
    assert o["SHIFT-PAD1"] == "MULTIACTIONBAR1BUTTON1" and o["CTRL-PADDUP"] == "MULTIACTIONBAR2BUTTON5"
    assert o["CTRL-SHIFT-PADDLEFT"] == "MULTIACTIONBAR3BUTTON8" and o["ALT-PADDRIGHT"] == "TARGETPARTYMEMBER1"
    assert o["PADLSHOULDER"] == "TARGETNEARESTFRIEND" and o["PADRSHOULDER"] == "TARGETNEARESTENEMY"
    assert o["CTRL-SHIFT-PADLSTICK"] == "ACTIONBUTTON12"
    t = temp(g)
    assert t["GamePadEmulateShift"] == "PADLTRIGGER" and t["GamePadEmulateCtrl"] == "PADRTRIGGER"
    assert t["GamePadEmulateAlt"] == "PADLSHOULDER" and t["SoftTargetInteract"] == "1" and t["CameraKeepCharacterCentered"] == "1"
    assert "SoftTargetForce" not in t                                   # D-003: left to the owner's own setting
    assert "CameraReduceUnexpectedMovement" not in t                     # missing on this build: skipped, no error
    assert len(g.forbidden) == 0, list(g.forbidden.values())             # bars and saved bindings untouched


def test_set_none_default_and_key_normalisation():
    rt, g, ns = runtime()
    before = len(g.printed)
    slash(g, "set shift-ctrl-pad1 multiactionbar4button1")
    assert ov(g)["CTRL-SHIFT-PAD1"] == "MULTIACTIONBAR4BUTTON1" and g.HelmCharDB.map["CTRL-SHIFT-PAD1"] == "MULTIACTIONBAR4BUTTON1"
    assert "CTRL-SHIFT-PAD1 = MULTIACTIONBAR4BUTTON1 (Left #1)" in out(g, before), out(g, before)
    slash(g, "set PAD1 none")
    assert "PAD1" not in ov(g) and g.HelmCharDB.map["PAD1"] == "none"
    slash(g, "set pad1 default")
    assert ov(g)["PAD1"] == "JUMP" and g.HelmCharDB.map["PAD1"] is None
    n = len(ov(g)); before = len(g.printed)
    slash(g, "set F5 JUMP")
    assert "Not a pad key" in out(g, before) and len(ov(g)) == n
    slash(g, "set ALT-SHIFT-PAD9 JUMP")
    assert "Not a pad key" in out(g, before)
    slash(g, "set padback togglecharacter0")
    assert ov(g)["PADBACK"] == "TOGGLECHARACTER0" and "isn't a binding command this client names" in out(g, before)
    assert ns.Map.NormalizeKey("alt-ctrl-shift-paddup") == "ALT-CTRL-SHIFT-PADDUP"
    # the saved changes survive a reload
    rt2, g2, ns2 = runtime(sv="HelmDB = { map = { PAD1 = 'none', ['CTRL-PAD1'] = 'JUMP' } }")
    assert "PAD1" not in ov(g2) and ov(g2)["CTRL-PAD1"] == "JUMP"      # the pre-0.2 account map seeds a character
    assert g2.HelmCharDB.map["CTRL-PAD1"] == "JUMP"
    # D-012: the map is per character; a character that has one ignores the account seed
    rt3, g3, ns3 = runtime(sv="HelmDB = { map = { PAD1 = 'none' } } HelmCharDB = { map = { PAD2 = 'SPELL:133', PAD3 = 'SPELL:x' } }")
    assert ov(g3)["PAD1"] == "JUMP" and ov(g3)["PAD2"] == "SPELL Spell133"
    assert ov(g3)["PAD3"] == "SPELL:x"                                  # a bad saved value: passed on, never an error
    slash(g3, "set pad3 item:6948")
    assert ov(g3)["PAD3"] == "ITEM item:6948" and g3.HelmCharDB.map["PAD3"] == "ITEM:6948"
    assert "PAD3 = ITEM:6948 (Item6948)" in list(g3.printed.values())[-1]
    slash(g3, "set pad4 spell:404")                                     # unknown spell: nothing bound, no error
    assert "PAD4" not in ov(g3)
    slash(g3, "set pad4 spell:abc")
    assert "Give a binding command" in list(g3.printed.values())[-1]


def test_off_in_combat_waits_for_regen():
    rt, g, ns = runtime()
    g.combat = True
    before = len(g.printed)
    slash(g, "off")
    assert len(ov(g)) == 54 and len(temp(g)) > 0                        # nothing touched in combat
    assert "applies when combat ends" in out(g, before)
    g.combat = False
    fire_before = len(g.printed)
    g.fire("PLAYER_REGEN_ENABLED")
    assert ov(g) == {} and temp(g) == {}, temp(g)                        # every override and temp value gone
    assert "waited for combat" in out(g, fire_before)
    g.fire("PLAYER_REGEN_ENABLED")                                       # nothing pending: silent
    assert out(g, fire_before).count("waited for combat") == 1
    slash(g, "on")
    assert len(ov(g)) == 54


def test_gamepad_ui_stands_down_and_comes_back():
    rt, g, ns = runtime()
    slash(g, "legend always")
    assert ns.Legend.frame.shown
    g.STYLE = 1
    before = len(g.printed)
    g.fire("INPUT_DEVICE_INTERFACE_TRANSITION", 1, 0)
    assert len(ov(g)) == 54                                              # waits a frame for Blizzard's own setup
    g.runTimers()
    assert ov(g) == {} and temp(g) == {} and not ns.Legend.frame.shown
    assert "stands down" in out(g, before)
    g.STYLE = 0
    g.fire("INPUT_DEVICE_INTERFACE_TRANSITION", 0, 1)
    g.runTimers()
    assert len(ov(g)) == 54 and temp(g)["GamePadEmulateCtrl"] == "PADRTRIGGER" and ns.Legend.frame.shown
    assert "back on your bars" in out(g, before)


def test_targeting_and_camera_switches():
    rt, g, ns = runtime()
    slash(g, "targeting off")
    t = temp(g)
    assert "SoftTargetEnemy" not in t and "GamePadEmulateShift" in t and "CameraFollowYawSpeed" in t
    slash(g, "camera off")
    assert set(temp(g)) == {"GamePadEmulateShift", "GamePadEmulateCtrl", "GamePadEmulateAlt"}
    slash(g, "targeting on")
    assert temp(g)["TargetAutoLock"] == "1"


def test_legend_layers_icons_and_names():
    rt, g, ns = runtime()
    L = ns.Legend
    assert L.frame is None                                               # auto: nothing until the pad is used
    g.fire("GAME_PAD_ACTIVE_CHANGED", True)
    f = L.frame
    assert f.shown and f.mouse is False                                  # locked: never blocks clicks
    assert not f.bg.shown                                                # locked: no dark backdrop (D-009)
    s = f.slots
    assert s.PAD1.text.txt == "Jump" and not s.PAD1.icon.shown                # base: A jumps
    assert s.PAD4.icon.tex == 5001 and s.PAD4.icon.shown and s.PAD4.key.txt == "Y" and s.PADDUP.key.txt == ""
    assert s.PAD2.text.txt == "Cancel" and s.PAD3.text.txt == "Interact" and s.PAD2.key.txt == "B"
    assert f.title.txt == "Bar 1", f.title.txt
    assert f.hint is None                                                # D-008: no hint text under the buttons
    sd = f.sides
    assert sd.PADLSHOULDER.label.txt == "Friend" and sd.PADRSHOULDER.label.txt == "Enemy", sd.PADLSHOULDER.label.txt
    assert sd.PADLTRIGGER.label.txt == "" and sd.PADRTRIGGER.label.txt == ""   # layer triggers: glyph only
    assert sd.PADLSHOULDER.name.txt == "LB" and sd.PADRTRIGGER.name.txt == "RT"  # no atlas in this mock: names
    g.MODS.shift = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert s.PAD1.icon.tex == 5101 and s.PADDLEFT.icon.tex == 5108 and f.title.txt == "LT · Bottom-left bar"
    assert sd.PADRSHOULDER.label.txt == "Enemy"
    g.MODS.ctrl = True
    g.fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
    assert s.PAD1.icon.tex == 5301 and f.title.txt == "LT+RT · Right bar"
    g.MODS.shift = g.MODS.ctrl = False
    g.MODS.alt = True
    g.fire("MODIFIER_STATE_CHANGED", "LALT", 1)
    assert s.PADDRIGHT.text.txt == "Party 1" and s.PADDUP.text.txt == "Self" and f.title.txt == "LB · targets"
    assert sd.PADRSHOULDER.label.txt == "Prev enemy" and sd.PADLSHOULDER.label.txt == "Friend"  # held L1 keeps its tap label
    g.MODS.alt = False
    # an empty slot and a hidden bar are dimmed
    g.ActionButton1.action = 999
    g.MultiBarBottomLeft.shown = False
    g.fire("ACTIONBAR_SLOT_CHANGED", 1)
    assert s.PAD4.alpha < 1 and s.PAD4.text.txt == "" and not s.PAD4.icon.shown
    g.MODS.shift = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert s.PAD1.alpha < 1 and s.PAD1.icon.tex == 5101                  # hidden bar: icon kept, dimmed
    g.MODS.shift = False
    # PlayStation names
    slash(g, "names ps")
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
    assert s.PAD2.key.txt == "Circle" and sd.PADLTRIGGER.name.txt == "L2" and sd.PADRSHOULDER.name.txt == "R1"
    # pad put down: hidden again in auto; never and always
    g.fire("GAME_PAD_ACTIVE_CHANGED", False)
    assert not f.shown
    slash(g, "legend always")
    assert f.shown
    slash(g, "legend never")
    assert not f.shown
    slash(g, "unlock")                                                   # unlocking shows it so it can be dragged
    assert f.shown and f.mouse is True and g.HelmDB.legend == "always"
    assert f.bg.shown                                                    # unlocked: backdrop shows the drag area
    f.scripts.OnDragStop(f)
    assert list(g.HelmDB.pos.values()) == ["BOTTOM", 12.5, 25]                # UIParent units: offsets x scale 1.25
    slash(g, "lock")
    assert f.mouse is False and not f.bg.shown


def test_orrery_menu_runs_the_slash_paths():
    rt, g, ns = runtime()
    regs = list(g.REG.values())
    assert len(regs) == 1 and regs[0].e == "Orrery.Register" and regs[0].spec.addon == "Helm"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    assert list(opts) == ["Enabled", "Legend", "Legend locked", "Legend size", "Button names", "Gamepad targeting", "Gamepad camera", "Pad cursor click", "Edit buttons (drag & drop)",
                          "Snapshot bars into Helm", "Print the key map", "Reset map and legend position"], list(opts)
    assert opts["Enabled"].get() is True and opts["Legend"].get() == "auto" and opts["Button names"].get() == "xbox"
    before = len(g.printed)
    opts["Enabled"].set(False)
    assert ov(g) == {} and temp(g) == {} and g.HelmDB.enabled is False
    assert "Off: pad overrides" in out(g, before)                       # same chat line as /helm off
    g.combat = True
    opts["Enabled"].set(True)
    assert ov(g) == {} and ns.Map.pending and "applies when combat ends" in out(g, before)   # combat deferral kept
    g.combat = False
    g.fire("PLAYER_REGEN_ENABLED")
    assert ov(g)["PAD1"] == "JUMP"
    assert opts["Legend size"].get() == 125
    opts["Legend size"].set(150)
    assert g.HelmDB.scale == 1.5 and opts["Legend size"].get() == 150 and "Legend size 150%." in list(g.printed.values())[-1]
    opts["Legend"].set("never")
    assert g.HelmDB.legend == "never"
    opts["Button names"].set("ps")
    assert g.HelmDB.names == "ps"
    opts["Gamepad targeting"].set(False)
    assert "SoftTargetEnemy" not in temp(g) and "GamePadEmulateShift" in temp(g)
    opts["Legend locked"].set(False)
    assert g.HelmDB.locked is False
    g.HelmCharDB.map["PAD1"] = "none"
    opts["Reset map and legend position"].run()
    assert ov(g)["PAD1"] == "JUMP"
    n = len(g.printed)
    regs[0].spec.open()
    assert "pad keys mapped" in out(g, n)                               # Open = /helm status


def test_static_rules():
    src = {p.name: p.read_text() for p in ROOT.glob("*.lua")}
    allsrc = "\n".join(src.values())
    # D-001: never the owner's saved bindings, never permanent CVars
    for bad in ("SetBinding(", "SetBindingClick(", "SaveBindings(", "SetCVar(", "C_CVar.SetCVar"):
        assert bad not in allsrc, bad
    # override changes only inside Map.Apply, behind the combat check
    apply = src["Map.lua"].split("function Map.Apply()", 1)[1]
    assert apply.index("InCombatLockdown()") < apply.index("ClearOverrideBindings")
    assert src["Map.lua"].count("SetOverrideBinding(") == 1 and allsrc.count("ClearOverrideBindings(") == 1
    # no globals except HelmDB, the slash command and the compartment function (rule 5): named frames make globals
    assert not re.search(r'CreateFrame\("[^"]+",\s*"', allsrc), "named frame"
    for m in re.finditer(r"^(\w+)\s*=", allsrc, re.M):
        assert m.group(1) in {"HelmDB", "SLASH_HELM1"}, m.group(1)
    assert re.findall(r"^function (\w+)\(", allsrc, re.M) == ["Helm_OnCompartmentClick"]
    # D-012: Helm never writes the owner's action bars (the 0.2.0 edit mode did, and wrecked a real layout)
    for bad in ("PlaceAction(", "PickupAction(", "C_ActionBar.SetAction", "PickupPetAction("):
        assert bad not in allsrc, bad


def test_legend_size_glyphs_and_no_text_over_icons():
    rt, g, ns = runtime()
    g.fire("GAME_PAD_ACTIVE_CHANGED", True)
    f, s = ns.Legend.frame, ns.Legend.frame.slots
    assert f.scale == 1.25                                               # D-007 default
    assert s.PAD4.icon.shown and s.PAD4.text.txt == "", s.PAD4.text.txt  # icon: no "Bar 1 #1" over it (Describe fix)
    assert s.PAD1.text.txt == "Jump"                                     # no icon: the label
    # Blizzard's glyph atlases when the client has them
    rt.execute('C_Texture = { GetAtlasInfo = function(a) if a:find("^Gamepad_") then return {} end end }')
    ns.Legend.Refresh()
    assert s.PAD2.badge.atlas == "Gamepad_Ltr_B_32" and s.PAD2.badge.shown and s.PAD2.key.txt == ""
    assert not s.PADDUP.badge.shown and s.PADDUP.key.txt == ""           # d-pad: the diamond says the direction
    sd = f.sides
    assert sd.PADLTRIGGER.icon.atlas == "Gamepad_Ltr_LTrigger_64" and sd.PADLTRIGGER.icon.shown and sd.PADLTRIGGER.name.txt == ""
    slash(g, "names ps")
    assert s.PAD4.badge.atlas == "Gamepad_Shp_Triangle_32" and sd.PADRSHOULDER.icon.atlas == "Gamepad_Shp_RShoulder_64"
    rt.execute('C_Texture = { GetAtlasInfo = function(a) return nil end }')   # atlas missing: names again
    ns.Legend.Refresh()
    assert not s.PAD4.badge.shown and s.PAD4.key.txt == "Triangle" and not sd.PADLTRIGGER.icon.shown and sd.PADLTRIGGER.name.txt == "L2"
    # size: command, saved scale, the Orrery row, bad values refused
    before = len(g.printed)
    slash(g, "size 175")
    assert g.HelmDB.scale == 1.75 and f.scale == 1.75 and "Legend size 175%." in list(g.printed.values())[before]
    slash(g, "size 90")
    assert g.HelmDB.scale == 1.75
    g.HelmDB.scale = "huge"
    assert ns.Legend.Scale() == 1                                        # junk in the DB: 100%
    g.HelmDB.scale = 50
    assert ns.Legend.Scale() == 1                                        # out of range: 100%


def test_legend_lights_held_buttons():
    rt, g, ns = runtime()
    g.fire("GAME_PAD_ACTIVE_CHANGED", True)
    f = ns.Legend.frame
    f.scripts.OnUpdate(f, 1)                                             # no C_GamePad: nothing lit, no error
    assert not f.slots.PAD1.glow.shown
    # mapped state: 1-based buttons; ButtonIndexToBinding is 0-based
    rt.execute('''
      BINDINGS = { [0] = "PAD1", [1] = "PAD2", [4] = "PADLSHOULDER", [7] = "PADRTRIGGER", [11] = "PADDUP" }
      DOWN = {}
      C_GamePad = {
        ButtonIndexToBinding = function(i) return BINDINGS[i] end,
        GetDeviceMappedState = function() local b = {} for i = 1, 16 do b[i] = DOWN[i] or false end
          return { buttonCount = 16, buttons = b } end,
      }''')
    real = g.C_GamePad.GetDeviceMappedState
    g.C_GamePad.GetDeviceMappedState = rt.eval("function() return nil end")  # pad unplugged: nil state, no error
    f.scripts.OnUpdate(f, 1)
    assert not f.slots.PAD1.glow.shown
    g.C_GamePad.GetDeviceMappedState = real
    rt.execute("DOWN[1] = true DOWN[5] = true DOWN[12] = true")       # PAD1, PADLSHOULDER, PADDUP
    f.scripts.OnUpdate(f, 0.01)
    assert not f.slots.PAD1.glow.shown                                   # throttled: not yet
    f.scripts.OnUpdate(f, 0.05)
    assert f.slots.PAD1.glow.shown and f.slots.PADDUP.glow.shown and f.sides.PADLSHOULDER.glow.shown
    assert not f.slots.PAD2.glow.shown and not f.sides.PADRTRIGGER.glow.shown
    rt.execute("DOWN = { [8] = true }")                                  # release all; hold RT
    f.scripts.OnUpdate(f, 0.06)
    assert not f.slots.PAD1.glow.shown and not f.sides.PADLSHOULDER.glow.shown and f.sides.PADRTRIGGER.glow.shown
    f.shown = False                                                      # hidden legend: Light() does nothing
    rt.execute("DOWN = { [1] = true }")
    ns.Legend.Light()
    assert not f.slots.PAD1.glow.shown


def test_edit_mode_drag_drop_and_menu():
    rt, g, ns = runtime()
    E = ns.Edit
    g.HelmDB.legend = "never"
    g.combat = True
    slash(g, "edit")
    assert not E.on and "Can't edit the buttons in combat." in list(g.printed.values())[-1]
    g.combat = False
    slash(g, "edit")
    f = ns.Legend.frame
    assert E.on and f.shown and f.bg.shown and E.bar.shown               # shown even with legend never; backdrop on
    assert f.slots.PAD4.mouse is True and f.title.txt == "Editing · Bar 1"
    s4, s1 = f.slots.PAD4, f.slots.PAD1
    # D-012: a spell dropped on Triangle -> Triangle holds it itself (this character); no bar is written
    g.CURSOR = ["spell", 12, "spell", 133]
    g.CURSOR = rt.table_from(g.CURSOR)
    s4.scripts.OnReceiveDrag(s4)
    assert g.CURSOR is None and g.HelmCharDB.map["PAD4"] == "SPELL:133" and ov(g)["PAD4"] == "SPELL Spell133"
    assert f.slots.PAD4.icon.tex == 7133 and "PAD4 = SPELL:133 (Spell133)" in list(g.printed.values())[-1]
    # an item by click-release, a macro (by name: indexes shift), a mount (its summon spell)
    g.CURSOR = rt.table_from(["item", 6948])
    s4.scripts.OnMouseUp(s4, "LeftButton")
    assert ov(g)["PAD4"] == "ITEM item:6948" and f.slots.PAD4.icon.tex == 14948
    s4.scripts.OnMouseUp(s4, "LeftButton")                              # empty cursor: a plain click does nothing
    assert g.HelmCharDB.map["PAD4"] == "ITEM:6948"
    g.CURSOR = rt.table_from(["macro", 1])
    s1.scripts.OnReceiveDrag(s1)                                         # Cross was Jump: any key can hold one now
    assert ov(g)["PAD1"] == "MACRO Heal me" and f.slots.PAD1.icon.tex == 9001
    g.CURSOR = rt.table_from(["mount", 77])
    s1.scripts.OnReceiveDrag(s1)
    assert ov(g)["PAD1"] == "SPELL Spell4077"
    # something Helm can't bind: refused, cursor kept
    g.CURSOR = rt.table_from(["petaction", 3])
    s1.scripts.OnReceiveDrag(s1)
    assert g.CURSOR is not None and ov(g)["PAD1"] == "SPELL Spell4077" and "can't" not in "x"
    assert "not that" in list(g.printed.values())[-1]
    g.CURSOR = None
    # drag an own icon off: a copy on the cursor, the key cleared
    s4.scripts.OnDragStart(s4)
    assert list(g.CURSOR.values()) == ["item", 6948] and g.HelmCharDB.map["PAD4"] == "none" and "PAD4" not in ov(g)
    s1.scripts.OnReceiveDrag(s1)                                         # ... and onto another key
    assert ov(g)["PAD1"] == "ITEM item:6948"
    # drag a bar-slot key off (D-pad up = main bar #2, a macro): a copy of what's there; the bar keeps it
    up = f.slots.PADDUP
    up.scripts.OnDragStart(up)
    assert list(g.CURSOR.values()) == ["macro", 1] and g.HelmCharDB.map["PADDUP"] == "none"
    g.CURSOR = None
    up.scripts.OnDragStart(up)                                           # nothing there now: no-op
    assert g.CURSOR is None
    # tabs: edit the L2 layer without holding anything
    E.bar.tabs[2].scripts.OnClick(E.bar.tabs[2])
    assert E.layer == "SHIFT-" and f.title.txt == "Editing · LT · Bottom-left bar" and f.slots.PAD1.icon.tex == 5101
    g.CURSOR = rt.table_from(["spell", 1, "spell", 2])
    s1.scripts.OnReceiveDrag(s1)
    assert g.HelmCharDB.map["SHIFT-PAD1"] == "SPELL:2" and ov(g)["PAD1"] == "ITEM item:6948"   # only the L2 layer
    assert f.title.txt == "Editing · LT · mixed" and f.slots.PAD1.icon.tex == 7002
    g.MODS.ctrl = True
    g.fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
    assert f.title.txt == "Editing · LT · mixed"                         # held keys don't move the edited layer
    g.MODS.ctrl = False
    # right-click menu: pick a bar slot for Cross on L2 -> same path as /helm set
    s1.scripts.OnMouseUp(s1, "RightButton")
    root = g.MENUS[len(g.MENUS)]
    kids = list(root.kids.values())
    assert kids[0].kind == "title" and kids[0].text == "A · LT"
    bars = [k for k in kids if k.kind == "button" and k.kids and len(k.kids) == 12]
    assert [b.text for b in bars][:3] == ["Main bar", "Bottom-left bar", "Bottom-right bar"], [b.text for b in bars]
    left = list(bars[4].kids.values())                                    # Left bar = MULTIACTIONBAR4
    assert left[0].isSelected() is False and left[0].init is not None    # icon of what's in that slot
    assert left[2].setSelected() == g.MenuResponse.CloseAll
    assert g.HelmCharDB.map["SHIFT-PAD1"] == "MULTIACTIONBAR4BUTTON3" and g.OVERRIDES["SHIFT-PAD1"] == "MULTIACTIONBAR4BUTTON3"
    assert "SHIFT-PAD1 = MULTIACTIONBAR4BUTTON3" in list(g.printed.values())[-1]   # the /helm set line
    common = {k.text: k for k in kids if k.kind == "radio"}
    common["Stop casting"].setSelected()
    assert g.HelmCharDB.map["SHIFT-PAD1"] == "STOPCASTING"
    common["Nothing"].setSelected()
    assert g.OVERRIDES["SHIFT-PAD1"] is None
    dflt = [k for k in kids if k.kind == "button" and k.text.startswith("Default: ")][0]
    assert dflt.text == "Default: Bottom-left #1"
    dflt.callback()
    assert g.HelmCharDB.map["SHIFT-PAD1"] is None and g.OVERRIDES["SHIFT-PAD1"] == "MULTIACTIONBAR1BUTTON1"
    # shoulders remap; triggers only explain
    l1, l2 = f.sides.PADLSHOULDER, f.sides.PADLTRIGGER
    n = len(g.MENUS)
    l2.scripts.OnMouseUp(l2, "RightButton")
    assert len(g.MENUS) == n
    l2.scripts.OnEnter(l2)
    assert "Selects a layer" in " ".join(str(v) for v in g.TIP.values())
    l1.scripts.OnMouseUp(l1, "RightButton")
    assert len(g.MENUS) == n + 1
    s4.scripts.OnEnter(s4)
    assert "Your bars don't change" in " ".join(str(v) for v in g.TIP.values())
    # combat closes edit mode; handlers then do nothing
    g.combat = True
    g.fire("PLAYER_REGEN_DISABLED")
    assert not E.on and not E.bar.shown and not f.slots.PAD4.mouse and not f.shown   # legend never: hidden again
    g.CURSOR = rt.table_from(["spell", 1, "spell", 5])
    s4.scripts.OnReceiveDrag(s4)
    s1.scripts.OnDragStart(s1)
    assert g.HelmCharDB.map["PAD4"] == "none" and g.HelmCharDB.map["PAD1"] == "ITEM:6948"
    assert g.HelmCharDB.map["SHIFT-PAD1"] is None and g.CURSOR[1] == "spell"   # the drag-off did nothing either
    g.combat = False
    slash(g, "edit")
    slash(g, "edit")
    assert not E.on and "Editing done." in list(g.printed.values())[-1]
    s4.scripts.OnReceiveDrag(s4)                                         # edit mode off: the legend takes nothing
    assert g.HelmCharDB.map["PAD4"] == "none"
    assert len(g.forbidden) == 0, list(g.forbidden.values())             # not one bar write in all of that


def test_snapshot_copies_bars_into_helm():
    rt, g, ns = runtime()
    g.MultiBarBottomLeft.actionButtons[2].action = 999                  # SHIFT-PAD2 presses an empty slot
    before = len(g.printed)
    slash(g, "snapshot")
    m = dict(g.HelmCharDB.map.items())
    assert m["PAD4"] == "SPELL:1001" and m["PADDUP"] == "MACRO:Heal me" and m["PADDRIGHT"] == "ITEM:6948"
    assert m["PADDLEFT"] == "SPELL:4077"                                 # main bar #5 holds a mount
    assert "PADDDOWN" not in m                                          # #4 is a flyout: stays on the bar
    assert m["SHIFT-PAD2"] == "none" and m["SHIFT-PAD1"] == "SPELL:1101"
    assert "PAD1" not in m and "PADLSHOULDER" not in m                  # commands aren't bar slots: unchanged
    o = ov(g)
    assert o["PAD4"] == "SPELL Spell1001" and o["PADDUP"] == "MACRO Heal me" and o["PADDDOWN"] == "ACTIONBUTTON4"
    assert "Snapshot: 34 pad keys" in out(g, before) and "1 empty" in out(g, before) and "1 left on the bars" in out(g, before), out(g, before)
    # the bars change afterwards: the pad doesn't
    g.ActionButton1.action = 999
    g.fire("ACTIONBAR_SLOT_CHANGED", 1)
    assert ov(g)["PAD4"] == "SPELL Spell1001" and len(g.forbidden) == 0
    slash(g, "legend always")
    assert ns.Legend.frame.slots.PAD4.icon.tex == 8001                  # the spell's own icon, not the bar's
    g.MODS.shift = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert ns.Legend.frame.title.txt == "LT · custom", ns.Legend.frame.title.txt   # every L2 slot is Helm's own now


def test_legend_dims_and_counts():
    rt, g, ns = runtime(sv="HelmCharDB = { map = { PAD2 = 'SPELL:50', PAD3 = 'ITEM:6948', PAD1 = 'SPELL:60', ['PADDDOWN'] = 'MACRO:Heal me' } }")
    slash(g, "legend always")
    f, M = ns.Legend.frame, ns.Map
    sl = f.slots
    def tint(k): return list(sl[k].icon.color.values())
    # nothing special: lit, no count (main bar #1 on Triangle, a plain spell on Circle)
    assert tint("PAD4") == [1, 1, 1] and sl["PAD4"].icon.desat is False and sl["PAD4"].count.txt == ""
    # an own harmful-only spell with range: no target at all -> dark; soft enemy in range -> lit; out of range -> dark
    g.SP[50] = rt.eval('{ usable = true, range = true, harmful = true, inrange = { softenemy = true, target = false } }')
    g.UNITS.softenemy = rt.eval('{ attack = true }')
    ns.Legend.States()
    assert tint("PAD2") == [1, 1, 1]
    g.UNITS.softenemy = None
    ns.Legend.States()
    assert tint("PAD2") == [0.35, 0.35, 0.35] and sl["PAD2"].icon.desat is True          # no valid target
    g.SP[50].inrange.target = True
    g.UNITS.target = rt.eval('{ attack = false }')                                       # a friendly hard target, near
    ns.Legend.States()
    assert sl["PAD2"].icon.desat is True                                                 # not attackable: still none
    g.SP[50].inrange.target = False
    g.UNITS.target = rt.eval('{ attack = true }')
    ns.Legend.States()
    assert sl["PAD2"].icon.desat is True                                                 # attackable, out of range
    g.SP[50].inrange.target = True
    ns.Legend.States()
    assert tint("PAD2") == [1, 1, 1] and sl["PAD2"].icon.desat is False                  # moved into range
    # a helpful spell with range and no target self-casts: lit; out of range of a target: dark
    g.SP[60] = rt.eval('{ usable = true, range = true, helpful = true, inrange = { target = false } }')
    g.UNITS.target = None
    ns.Legend.States()
    assert tint("PAD1") == [1, 1, 1]
    g.SP[60].harmful = True                                                              # both ways (e.g. a shock)
    ns.Legend.States()
    assert tint("PAD1") == [1, 1, 1]                                                     # self-casts: lit
    g.SP[60].harmful = False
    g.UNITS.target = rt.eval('{ attack = false }')
    ns.Legend.States()
    assert sl["PAD1"].icon.desat is True
    g.SP[60].inrange.target = None                                                       # no check applies: lit
    ns.Legend.States()
    assert sl["PAD1"].icon.desat is False
    # not enough mana: blue, not desaturated; unusable: dark
    g.SP[60] = rt.eval('{ usable = false, power = true }')
    ns.Legend.States()
    assert tint("PAD1") == [0.5, 0.5, 1] and sl["PAD1"].icon.desat is False
    g.SP[60].power = False
    ns.Legend.States()
    assert sl["PAD1"].icon.desat is True
    # items: a consumable shows its count (with charges); out of them -> "0", dark
    g.ITEMS[6948] = rt.eval('{ n = 5, consumable = true }')
    ns.Legend.States()
    assert sl["PAD3"].count.txt == "5" and tint("PAD3") == [1, 1, 1]
    g.ITEMS[6948].n = 0
    ns.Legend.States()
    assert sl["PAD3"].count.txt == "0" and sl["PAD3"].icon.desat is True
    g.ITEMS[6948] = rt.eval('{ n = 1 }')                                                 # a single non-consumable
    ns.Legend.States()
    assert sl["PAD3"].count.txt is None
    # item range restricted in combat: no error, left lit
    g.ITEMS[6948] = rt.eval('{ n = 1, range = true }')
    g.IN_COMBAT_ITEM_RANGE_BLOCKED = True
    ns.Legend.States()
    assert sl["PAD3"].icon.desat is False
    g.IN_COMBAT_ITEM_RANGE_BLOCKED = False
    # a bar slot (Triangle = main bar #1): Blizzard's display count, even a secret one, straight to SetText
    g.ACT[1] = rt.eval('{ usable = true, count = SECRET }')
    ns.Legend.States()
    assert rt.eval("function(t) return rawequal(t, SECRET) end")(sl["PAD4"].count.txt)
    g.ACT[1] = rt.eval('{ usable = true, range = true, inrange = { target = false } }')  # bar spell 1001, not harmful
    ns.Legend.States()
    assert sl["PAD4"].icon.desat is True                                                 # target exists, out of range
    # own spell counts may be secret too
    g.SP[50].count = g.SECRET
    ns.Legend.States()
    assert rt.eval("function(t) return rawequal(t, SECRET) end")(sl["PAD2"].count.txt)
    # macros: no state, lit; the poll runs the update on its own
    assert tint("PADDDOWN") == [1, 1, 1]
    g.SP[60] = rt.eval('{ usable = true }')
    ns.Legend.States()
    g.SP[60].usable = False
    f.scripts.OnUpdate(f, 0.1)
    assert sl["PAD1"].icon.desat is False                                               # 0.1 s: not polled yet
    f.scripts.OnUpdate(f, 0.15)                                                         # 0.25 s: state poll ran
    assert sl["PAD1"].icon.desat is True


def test_cooldown_swipes():
    rt, g, ns = runtime(sv="HelmCharDB = { map = { PAD2 = 'SPELL:50', PAD3 = 'ITEM:6948', PADDDOWN = 'MACRO:Heal me' } }")
    slash(g, "legend always")
    sl = ns.Legend.frame.slots
    cd = lambda k: sl[k].cd.cdv
    assert cd("PAD2") is None and cd("PAD4") is None and cd("PAD3") is None          # nothing cooling down
    # spells and bar slots: the Duration object goes to the frame untouched (even a secret one)
    g.SP[50] = rt.eval('{ usable = true, dur = SECRET }')
    g.ACT[1] = rt.eval('{ usable = true, dur = SECRET }')
    ns.Legend.States()
    assert cd("PAD2")[1] == "dur" and rt.eval("function(t) return rawequal(t[2], SECRET) end")(sl["PAD2"].cd.cdv)
    assert cd("PAD4")[1] == "dur"
    g.SP[50].dur = None
    ns.Legend.States()
    assert cd("PAD2") is None                                                           # cleared when it ends
    # items: start and duration (not secret)
    g.ITEMS[6948] = rt.eval('{ n = 3, consumable = true, cd = { 100, 60 } }')
    ns.Legend.States()
    assert list(cd("PAD3").values()) == ["time", 100, 60]
    g.ITEMS[6948].cd = None
    ns.Legend.States()
    assert cd("PAD3") is None
    # macros and empty keys: no swipe
    g.ACT[1].dur = None
    sl["PADDDOWN"].cd.cdv = rt.eval('{ "stale" }')
    ns.Legend.States()
    assert cd("PADDDOWN") is None and cd("PAD4") is None
    # the swipe sits under the glyph, count and glow
    s2 = sl["PAD2"]
    assert s2.over.level > s2.cd.GetFrameLevel(s2.cd)
    assert len(g.forbidden) == 0


def test_trigger_watch_restores_and_reports():
    rt, g, ns = runtime()
    rt.execute('''
      BINDINGS = { [7] = "PADRTRIGGER" } DOWN = {}
      C_GamePad = { ButtonIndexToBinding = function(i) return BINDINGS[i] end,
        GetDeviceMappedState = function() local b = {} for i = 1, 16 do b[i] = DOWN[i] or false end
          return { buttonCount = 16, buttons = b } end }''')
    ev = g.EVENTS.PLAYER_ENTERING_WORLD
    tick = lambda: ev.scripts.OnUpdate(ev, 0.5)
    frame = lambda: ev.scripts.OnUpdate(ev, 0.01)
    def kicks(): return [v for v in g.SETS.values() if v == "GamePadEmulateCtrl=none"]
    tick()
    n = len(g.printed)
    # the client resets the Ctrl emulation: put back, said once
    g.TEMP.GamePadEmulateCtrl = "PADLSHOULDER"
    tick()
    assert g.TEMP.GamePadEmulateCtrl == "PADRTRIGGER"
    assert "The game reset GamePadEmulateCtrl to PADLSHOULDER (pad cursor off); Helm put it back." in out(g, n), out(g, n)
    g.TEMP.GamePadEmulateCtrl = "none"
    tick()
    assert g.TEMP.GamePadEmulateCtrl == "PADRTRIGGER" and len(g.printed) == n + 1          # fixed again, not said again
    # D-016: the pad cursor closing (loot, gossip) re-applies the emulation, within a frame; it ends where it was
    g.CURSORMODE = True
    frame()
    assert len(kicks()) == 0
    g.CURSORMODE = False
    frame()
    assert len(kicks()) == 1
    assert g.TEMP.GamePadEmulateCtrl == "PADRTRIGGER" and g.TEMP.GamePadEmulateShift == "PADLTRIGGER"
    frame()
    assert len(kicks()) == 1                                                             # only on the transition
    # R2 held, Ctrl not down: after a second, reported and kicked; a tap isn't
    g.DOWN[8] = True
    tick()
    g.DOWN[8] = False
    tick()
    g.DOWN[8] = True
    tick()
    assert len(g.printed) == n + 1 and len(kicks()) == 1                                 # strikes reset by the release
    tick()
    msg = list(g.printed.values())[-1]
    assert "RT is held but the game isn't treating it as Ctrl: pad cursor off" in msg and "cursor left click = nil" in msg, msg
    assert "Helm re-applied the trigger settings" in msg and len(kicks()) == 2
    # still stuck after the kick: said once more, pointing at the cursor-click option
    tick(); tick()
    msg = list(g.printed.values())[-1]
    assert len(g.printed) == n + 3 and "Re-applying didn't fix it: try /helm cursorclick cross" in msg, msg
    tick(); tick()
    assert len(g.printed) == n + 3 and len(kicks()) == 4                                  # kicks continue, quietly
    # the kick worked: Ctrl down while held -> a later failure is fresh (kicked, no "didn't fix")
    g.MODS.ctrl = True
    tick()
    g.MODS.ctrl = False
    tick(); tick()
    assert len(g.printed) == n + 3 and len(kicks()) == 5                                  # same cause: kicked, not said
    g.MODS.ctrl = True
    tick()
    g.MODS.ctrl = False
    g.CURSORMODE = True                                                                  # a new cause after it worked
    tick(); tick()
    msg = list(g.printed.values())[-1]
    assert len(g.printed) == n + 4 and "pad cursor ON" in msg and "Helm re-applied" in msg, msg   # not "didn't fix"
    g.CURSORMODE = False
    frame()
    # cursorclick cross: a temp CVar while Helm is on, gone with it
    g.DOWN[8] = False
    slash(g, "cursorclick cross")
    assert g.TEMP.GamePadCursorLeftClick == "PAD1" and g.HelmDB.cursorclick == "cross"
    assert "clicks with Cross" in list(g.printed.values())[-1]
    slash(g, "cursorclick rt")
    assert g.TEMP.GamePadCursorLeftClick is None
    slash(g, "cursorclick cross")
    # Helm off: no watching, no putting back, no kicks; its temp settings are gone
    slash(g, "off")
    assert g.TEMP.GamePadCursorLeftClick is None
    m, k = len(g.printed), len(kicks())
    g.TEMP.GamePadEmulateCtrl = "PADLSHOULDER"
    g.CURSORMODE = True
    frame()
    g.CURSORMODE = False
    frame(); tick(); tick()
    assert g.TEMP.GamePadEmulateCtrl == "PADLSHOULDER" and len(g.printed) == m and len(kicks()) == k
    ns.Map.Kick()                                                                        # holds nothing: writes nothing
    assert len(kicks()) == k and g.TEMP.GamePadEmulateShift is None

def test_refused_settings_are_reported_and_probed():
    rt, g, ns = runtime()
    msgs = "\n".join(list(g.printed.values()))
    assert "client refused" not in msgs                                  # a missing camera CVar alone: no layer warning
    slash(g, "probe")
    out = "\n".join(list(g.printed.values())[-4:])
    assert "emulate shift PADLTRIGGER · ctrl PADRTRIGGER · alt PADLSHOULDER" in out, out
    assert "pad cursor off" in out and "CTRL-PAD1 -> MULTIACTIONBAR2BUTTON1" in out
    assert "REJECTED CameraReduceUnexpectedMovement" in out              # listed in the probe, not warned
    # the client refuses the Ctrl emulation (e.g. RT reserved): one warning, and the probe names it
    rt2, g2, ns2 = runtime(sv='MISSING.GamePadEmulateCtrl = true CURSORMODE = true')
    msgs = list(g2.printed.values())
    assert sum("client refused some pad settings" in m for m in msgs) == 1, msgs
    g2.SlashCmdList.HELM("off")
    g2.SlashCmdList.HELM("on")
    assert sum("client refused some pad settings" in m for m in list(g2.printed.values())) == 1   # once per session
    g2.SlashCmdList.HELM("probe")
    out = "\n".join(list(g2.printed.values())[-5:])
    assert "REJECTED GamePadEmulateCtrl = PADRTRIGGER" in out and "pad cursor ON" in out, out
    # silently ignored (no error, value unchanged): still caught by the read-back
    rt3, g3, ns3 = runtime(sv='IGNORED.GamePadEmulateCtrl = true')
    assert sum("client refused some pad settings" in m for m in list(g3.printed.values())) == 1
    g3.SlashCmdList.HELM("probe")
    assert "REJECTED GamePadEmulateCtrl = PADRTRIGGER (client has nil)" in "\n".join(list(g3.printed.values())[-5:])


def main():
    test_boot_maps_bars_and_sets_temp_cvars()
    test_set_none_default_and_key_normalisation()
    test_off_in_combat_waits_for_regen()
    test_gamepad_ui_stands_down_and_comes_back()
    test_targeting_and_camera_switches()
    test_legend_layers_icons_and_names()
    test_legend_size_glyphs_and_no_text_over_icons()
    test_legend_lights_held_buttons()
    test_edit_mode_drag_drop_and_menu()
    test_orrery_menu_runs_the_slash_paths()
    test_snapshot_copies_bars_into_helm()
    test_legend_dims_and_counts()
    test_cooldown_swipes()
    test_trigger_watch_restores_and_reports()
    test_refused_settings_are_reported_and_probed()
    test_static_rules()
    print("Helm harness: OK")


if __name__ == "__main__":
    main()
