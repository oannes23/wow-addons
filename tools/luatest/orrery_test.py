"""Offline harness for Orrery (addons/Orrery/SPEC.md, repo ADR 0003): the options bus, the addon list, the menu, the
minimap-rim button.

  uv run --no-project --with lupa python tools/luatest/orrery_test.py
"""
import math
import re
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Orrery"

MOCK = r"""
printed = {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
-- AddOns list: index -> { name, title, meta = {}, loaded }
ADDONS = {}
local function find(i) if type(i) == "number" then return ADDONS[i] end for _, a in ipairs(ADDONS) do if a.name == i then return a end end end
C_AddOns = {
  GetNumAddOns = function() return #ADDONS end,
  GetAddOnInfo = function(i) local a = find(i) return a.name, a.title, "", true, nil, "INSECURE" end,
  GetAddOnMetadata = function(i, f) local a = find(i) return a and a.meta[f] end,
  IsAddOnLoaded = function(n) local a = find(n) return a and a.loaded, a and a.loaded end,
}
C_Texture = { GetAtlasInfo = function() return nil end }
-- EventRegistry: CallbackRegistryMixin semantics (func(owner, ...); errors reported, not raised: securecallfunction).
callbackErrors = {}
EventRegistry = { cbs = {} }
function EventRegistry:RegisterCallback(e, f, owner) self.cbs[e] = self.cbs[e] or {} self.cbs[e][owner] = f return owner end
function EventRegistry:TriggerEvent(e, ...)
  for owner, f in pairs(self.cbs[e] or {}) do
    local ok, err = pcall(f, owner, ...)
    if not ok then callbackErrors[#callbackErrors + 1] = err end
  end
end
-- Menu: a recording description tree.
MenuResponse = { Open = 1, Refresh = 2, Close = 3, CloseAll = 4 }
local function desc(kind, text)
  local d = { kind = kind, text = text, children = {}, enabled = true }
  local function add(c) d.children[#d.children + 1] = c return c end
  function d:CreateTitle(t) return add(desc("title", t)) end
  function d:CreateDivider() return add(desc("divider")) end
  function d:CreateButton(t, cb) local c = add(desc("button", t)) c.callback = cb return c end
  function d:CreateCheckbox(t, is, set) local c = add(desc("checkbox", t)) c.isSelected, c.setSelected = is, set return c end
  function d:CreateRadio(t, is, set) local c = add(desc("radio", t)) c.isSelected, c.setSelected = is, set return c end
  function d:SetTooltip(f) self.tooltip = f end
  function d:SetEnabled(v) self.enabled = v end
  function d:AddInitializer(f) self.init = f end
  return d
end
MENUS = {}
MenuUtil = { CreateContextMenu = function(owner, gen) local root = desc("root") gen(owner, root) MENUS[#MENUS + 1] = { owner = owner, root = root } return root end }
function lastMenu() return MENUS[#MENUS].root end
-- Tooltips
TIP = {}
function GameTooltip_SetTitle(tt, t) TIP[#TIP + 1] = t end
function GameTooltip_AddNormalLine(tt, t) TIP[#TIP + 1] = t end
GameTooltip = { SetOwner = function() end, Show = function() end, Hide = function() end }
-- Frames
named = {}
local function region()
  local r = { shown = true, points = {} }
  for _, m in ipairs({ "SetSize", "SetFrameStrata", "SetFrameLevel", "RegisterForClicks", "RegisterForDrag",
    "SetHighlightTexture", "SetTexture", "SetAllPoints", "AddMaskTexture", "SetAtlas" }) do r[m] = function() end end
  function r:SetPoint(...) self.points = { ... } end
  function r:ClearAllPoints() self.points = {} end
  function r:Show() self.shown = true end function r:Hide() self.shown = false end
  function r:CreateTexture() return region() end function r:CreateMaskTexture() return region() end
  function r:SetScript(e, f) self.scripts = self.scripts or {} self.scripts[e] = f end
  return r
end
FRAMES = {}
function CreateFrame(kind, name) if name then named[#named + 1] = name end local f = region() FRAMES[#FRAMES + 1] = f return f end
Minimap = region()
function Minimap:GetWidth() return 140 end
function Minimap:GetCenter() return 500, 400 end
function Minimap:GetEffectiveScale() return 2 end
CURSOR = { 0, 0 }
function GetCursorPosition() return CURSOR[1], CURSOR[2] end
local loaded
EventUtil = { ContinueOnAddOnLoaded = function(_, f) loaded = f end }
function boot() loaded() end
SlashCmdList = {}
"""

OURS = r"""
ADDONS = {
  { name = "Wuwei", title = "Wuwei", loaded = true, meta = { Author = "oannes23", Version = "0.11.1", IconTexture = "Interface\\Icons\\X",
    AddonCompartmentFunc = "Wuwei_OnCompartmentClick" } },
  { name = "Orrery", title = "Orrery", loaded = true, meta = { Author = "oannes23", Version = "0.1.0" } },
  { name = "Details", title = "Details!", loaded = true, meta = { Author = "someone" } },
  { name = "Athanor", title = "Athanor", loaded = false, meta = { Author = "oannes23", Version = "0.2.0" } },
  { name = "Helm", title = "Helm", loaded = true, meta = { Author = "oannes23", Version = "0.1.0" } },
  { name = "Guest", title = "Guest", loaded = true, meta = { Author = "friend" } },
}
compartmentCalls = {}
function Wuwei_OnCompartmentClick(...) compartmentCalls[#compartmentCalls + 1] = { ... } end
"""


def runtime(setup=OURS, sv=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    rt.execute(setup)
    if sv:
        rt.execute(sv)
    before = set(rt.eval("(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()").values())
    ns = rt.table()
    toc = (ROOT / "Orrery_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("Orrery", ns)
    g = rt.globals()
    g.boot()
    after = set(rt.eval("(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()").values())
    return rt, g, ns, after - before


def out(g, since=0):
    return "\n".join(list(g.printed.values())[since:])


def kids(d):
    return list(d.children.values())


def row(root, prefix):
    for c in kids(root):
        if c.text and c.text.startswith(prefix):
            return c
    raise AssertionError(f"no row {prefix!r} in {[c.text for c in kids(root)]}")


def register(rt, spec_lua):
    rt.execute(f'EventRegistry:TriggerEvent("Orrery.Register", {spec_lua})')


FAKE = r"""{ addon = "Helm", open = function() opened = (opened or 0) + 1 end, options = {
  { type = "header", label = "Pad" },
  { type = "toggle", label = "Enabled", get = function() return S.on end, set = function(v) S.on = v S.sets = (S.sets or 0) + 1 end, tip = "Off clears it." },
  { type = "choice", label = "Legend", get = function() return S.legend end, set = function(v) S.legend = v end,
    values = { { "auto", "Auto" }, { "never", "Never" } } },
  { type = "action", label = "Reset", run = function() S.reset = true end },
} }"""


def test_lists_our_addons_sorted_without_itself():
    rt, g, ns, _ = runtime()
    lst = list(ns.Registry.List("Orrery").values())
    assert [a.name for a in lst] == ["Athanor", "Helm", "Wuwei"], [a.name for a in lst]   # Details/Guest aren't ours
    w = lst[2]
    assert w.version == "0.11.1" and w.icon == "Interface\\Icons\\X" and w.loaded and w.compartment is not None
    assert not lst[0].loaded
    register(rt, '{ addon = "Guest", options = {} }')                                    # D-002: registered = listed
    assert [a.name for a in ns.Registry.List("Orrery").values()] == ["Athanor", "Guest", "Helm", "Wuwei"]


def test_menu_rows_toggle_choice_action_and_open():
    rt, g, ns, _ = runtime()
    g.S = rt.eval("{ on = true, legend = 'auto' }")
    register(rt, FAKE)
    g.Orrery_OnCompartmentClick()
    root = g.lastMenu()
    assert kids(root)[0].text == "Orrery" and kids(root)[0].kind == "title"
    helm = row(root, "Helm")
    assert "0.1.0" in helm.text
    k = kids(helm)
    assert [c.kind for c in k] == ["title", "checkbox", "button", "button", "divider", "button"], [c.kind for c in k]
    tog = k[1]
    assert tog.isSelected() is True
    assert tog.setSelected() == g.MenuResponse.Refresh and g.S.on is False and g.S.sets == 1   # D-004: stays open
    assert tog.isSelected() is False
    tog.tooltip(None)
    assert "Off clears it." in list(g.TIP.values())
    choice = k[2]
    assert choice.text == "Legend: Auto", choice.text
    radios = kids(choice)
    assert [r.text for r in radios] == ["Auto", "Never"] and radios[0].isSelected() and not radios[1].isSelected()
    assert radios[1].setSelected() == g.MenuResponse.Refresh and g.S.legend == "never" and radios[1].isSelected()
    assert k[3].callback() == g.MenuResponse.CloseAll and g.S.reset is True
    assert k[5].text == "Open" and k[5].callback() == g.MenuResponse.CloseAll and g.opened == 1     # spec.open wins


def test_unregistered_and_unloaded_rows():
    rt, g, ns, _ = runtime()
    g.SlashCmdList.ORRERY("")
    root = g.lastMenu()
    w = row(root, "Wuwei")
    k = kids(w)
    assert k[0].kind == "title" and "slash command" in k[0].text
    assert k[-1].text == "Open"
    k[-1].callback()
    call = list(g.compartmentCalls[1].values())
    assert call == ["Wuwei", "LeftButton"], call                                  # Blizzard's compartment call shape
    a = row(root, "Athanor")
    assert a.enabled is False and len(kids(a)) == 0                               # D-002: shown, greyed out
    a.tooltip(None)
    assert any("Not loaded" in t for t in g.TIP.values())
    h = row(root, "Helm")
    assert not any(c.text == "Open" for c in kids(h))                             # no compartment func, no spec.open
    assert g.MENUS[1].owner is None                                               # slash: at the cursor


def test_malformed_options_dropped_and_broken_callbacks_contained():
    rt, g, ns, _ = runtime()
    before = len(g.printed)
    register(rt, r"""{ addon = "Wuwei", options = {
      { type = "toggle", label = "No setter", get = function() return true end },
      { type = "slider", label = "Unknown type", get = function() end, set = function() end },
      { type = "choice", label = "Empty", get = function() end, set = function() end, values = {} },
      { type = "toggle", label = "Boom", get = function() error("get exploded") end, set = function() error("set exploded") end },
      { type = "action", label = "Fine", run = function() fine = true end },
    } }""")
    assert "Wuwei: 3 malformed option(s) ignored." in out(g, before), out(g, before)
    assert len(ns.Registry.specs.Wuwei.options) == 2
    register(rt, '"not a table"')
    register(rt, '{ options = {} }')
    assert len(g.callbackErrors) == 0                                             # malformed specs ignored quietly
    g.SlashCmdList.ORRERY("")
    w = row(g.lastMenu(), "Wuwei")
    boom = kids(w)[0]
    assert boom.isSelected() is False                                             # get failed: shown unchecked
    boom.setSelected()
    boom.isSelected()
    msgs = [m for m in list(g.printed.values())[before:] if "Boom failed" in m]
    assert len(msgs) == 1 and "get exploded" in msgs[0], msgs                     # printed once per option
    kids(w)[1].callback()
    assert g.fine is True
    register(rt, '{ addon = "Wuwei", options = { { type = "header", label = "Only" } } }')   # re-register replaces
    assert len(ns.Registry.specs.Wuwei.options) == 1


def test_button_rim_drag_lock_hide_reset():
    rt, g, ns, _ = runtime()
    B = ns.Button
    f = B.frame
    assert f is not None and f.shown
    x, y = B.Offset(0)
    assert abs(x - 80) < 1e-9 and abs(y) < 1e-9                                   # radius = 140/2 + 10
    x, y = B.Offset(90)
    assert abs(x) < 1e-9 and abs(y - 80) < 1e-9
    pts = list(f.points.values())
    ex, ey = B.Offset(200)
    assert pts[0] == "CENTER" and abs(pts[3] - ex) < 1e-9 and abs(pts[4] - ey) < 1e-9
    g.CURSOR[1], g.CURSOR[2] = 1000, 1000                                         # /2 scale -> (500, 500): straight up
    f.scripts.OnDragStart(f)
    assert f.scripts.OnUpdate is not None
    f.scripts.OnUpdate(f)
    assert abs(g.OrreryDB.angle - 90) < 1e-9
    g.CURSOR[1], g.CURSOR[2] = 800, 700                                           # (400, 350): down-left -> 206.57°
    f.scripts.OnUpdate(f)
    assert abs(g.OrreryDB.angle - (180 + math.degrees(math.atan2(50, 100)))) < 1e-9
    f.scripts.OnDragStop(f)
    assert f.scripts.OnUpdate is None
    g.SlashCmdList.ORRERY("lock")
    f.scripts.OnDragStart(f)
    assert f.scripts.OnUpdate is None                                             # locked: no drag
    g.SlashCmdList.ORRERY("hide")
    assert not f.shown and g.OrreryDB.hidden
    g.SlashCmdList.ORRERY("show")
    assert f.shown
    g.SlashCmdList.ORRERY("reset")
    assert g.OrreryDB.angle == 200
    f.scripts.OnClick(f)
    assert rt.eval('function(a, b) return rawequal(a, b) end')(g.MENUS[1].owner, f)   # closes with the button


def test_hidden_at_boot_builds_nothing_and_own_options():
    rt, g, ns, _ = runtime(sv="OrreryDB = { hidden = true, angle = 33 }")
    assert ns.Button.frame is None
    g.Orrery_OnCompartmentClick()
    root = g.lastMenu()
    k = kids(root)
    assert k[-3].kind == "divider" and k[-2].text == "Lock button" and k[-1].text == "Hide button"
    assert k[-2].isSelected() is False
    k[-2].setSelected()
    assert g.OrreryDB.locked is True
    g.SlashCmdList.ORRERY("show")
    assert ns.Button.frame is not None and ns.Button.frame.shown


def test_static_rules():
    rt, g, ns, new_globals = runtime()
    allowed = {"OrreryDB", "SLASH_ORRERY1", "Orrery_OnCompartmentClick"}
    assert new_globals <= allowed, new_globals - allowed
    assert len(g.named) == 0
    src = "\n".join(p.read_text() for p in ROOT.rglob("*.lua"))
    for db in ("HelmDB", "WuweiDB", "AppraiserDB", "AthanorDB", "HeadcountDB"):    # ADR 0003 rule 3
        assert db not in src, db
    assert re.search(r'EventRegistry:RegisterCallback\(R\.EVENT', src)
    assert 'R.EVENT = "Orrery.Register"' in src


def main():
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print(f"{len(tests)} passed")


if __name__ == "__main__":
    main()
