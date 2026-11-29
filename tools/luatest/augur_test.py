"""Offline harness for Augur (addons/Augur/SPEC.md, repo ADR 0004): provider contract, depth tiers and budget, built-in
rows, secret guards, cursor anchor, live rebuild, the Orrery rows.

  uv run --no-project --with lupa python tools/luatest/augur_test.py
"""
import re
from pathlib import Path

from lupa import lua51

REPO = Path(__file__).resolve().parents[2]
ROOT = REPO / "addons" / "Augur"

MOCK = r"""
printed = {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
SECRETS = {}
function issecretvalue(v) return v ~= nil and SECRETS[v] == true end
MOD = { shift = false, alt = false }
function IsShiftKeyDown() return MOD.shift end
function IsAltKeyDown() return MOD.alt end
combat = false
function InCombatLockdown() return combat end
function strsplit(sep, s) local out = {} for p in (s .. sep):gmatch("(.-)%" .. sep) do out[#out + 1] = p end return unpack(out) end

local function tooltip(name)
  local t = { name = name, lines = {}, shown = false, info = true, refreshed = 0 }
  function t:AddLine(text, r, g, b) self.lines[#self.lines + 1] = { text = text, color = r and { r, g, b } or nil } end
  function t:AddDoubleLine(l, r) self.lines[#self.lines + 1] = { text = l, right = r } end
  function t:SetOwner(owner, anchor) self.owner, self.anchor = owner, anchor end
  function t:ClearAllPoints() self.cleared = true end
  function t:SetPoint() end
  function t:IsShown() return self.shown end
  function t:GetPrimaryTooltipInfo() return self.info or nil end
  function t:RefreshData() self.refreshed = self.refreshed + 1 end
  return t
end
GameTooltip, ItemRefTooltip, ShoppingTooltip1, EmbeddedItemTooltip = tooltip("Game"), tooltip("ItemRef"), tooltip("Shop"), tooltip("Embedded")
ShoppingTooltip1.isShopping = true
UIParent, WorldFrame, SomeButton = { n = "UIParent" }, { n = "WorldFrame" }, { n = "Button" }

Enum = { TooltipDataType = { Item = 0, Spell = 1, Unit = 2, Object = 4, Currency = 5, UnitAura = 7, Mount = 10, Quest = 23 } }
POST = {}
TooltipDataProcessor = { AddTooltipPostCall = function(e, f) POST[e] = POST[e] or {} table.insert(POST[e], f) end }
function show(tt, kind, data)
  tt.lines = {}
  for _, f in ipairs(POST[Enum.TooltipDataType[kind]] or {}) do f(tt, data) end
  return tt.lines
end

CALLBACKS, REG = {}, {}
EventRegistry = {
  RegisterCallback = function(self, e, f, owner) CALLBACKS[e] = CALLBACKS[e] or {} table.insert(CALLBACKS[e], { f, owner }) end,
  TriggerEvent = function(self, e, ...) REG[#REG + 1] = { e = e, spec = ... }
    for _, c in ipairs(CALLBACKS[e] or {}) do c[1](c[2], ...) end end,
}

COUNTS = { [4306] = { 23, 63 } } -- bags, bags+bank
C_Item = {
  GetItemCount = function(id, bank) local c = COUNTS[id] if not c then return 0 end return bank and c[2] or c[1] end,
  GetItemInfo = function(id) if id == 4306 then return "Silk Cloth", "link", 1, 13, 0, "Trade", "Cloth", 200 end
    if id == 2589 then return "Linen Cloth", "link", 1, 1, 0, "Trade", "Cloth", 1 end end,
  GetItemInfoInstant = function(id) return id, "Trade", "Cloth", "", 132891 end,
}
UNITS = { ["Creature-0-1-2-3-1234-99"] = "mouseover", ["Player-1-0ABC"] = "mouseover" }
TARGET = { exists = true, name = "Grunt", isPlayer = false }
function UnitTokenFromGUID(g) return UNITS[g] end
function UnitExists(u) if u == "mouseovertarget" then return TARGET.exists end return true end
function UnitName(u) if u == "mouseovertarget" then return TARGET.name end return "x" end
function UnitIsUnit(a, b) if a == "mouseovertarget" and b == "player" then return TARGET.isPlayer end return false end

function GameTooltip_SetDefaultAnchor(tt, parent) tt:SetOwner(parent, "ANCHOR_NONE") end
function hooksecurefunc(name, post) local orig = _G[name] _G[name] = function(...) orig(...) post(...) end end

EVENTS = {}
function CreateFrame() local f = { scripts = {} } function f:SetScript(e, fn) self.scripts[e] = fn end
  function f:RegisterEvent(e) EVENTS[e] = self end return f end
function fire(e, ...) local f = EVENTS[e] if f then f.scripts.OnEvent(f, e, ...) end end
local loaded
EventUtil = { ContinueOnAddOnLoaded = function(_, f) loaded = f end }
function boot() loaded() end
SlashCmdList = {}
"""


def runtime(sv=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if sv:
        rt.execute(sv)
    snap = "(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()"
    before = set(rt.eval(snap).values())
    ns = rt.table()
    toc = (ROOT / "Augur_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("Augur", ns)
    g = rt.globals()
    g.boot()
    return rt, g, ns, set(rt.eval(snap).values()) - before


def texts(lines):
    return [l.text + (" | " + l.right if l.right else "") for l in lines.values()]


def provide(rt, spec_lua):
    return rt.execute(f'local s = {spec_lua} EventRegistry:TriggerEvent("Augur.Provide", s) return s')


WUWEI_LIKE = """{ addon = "Wuwei", kind = "item", order = 50, rows = function(ctx)
  if ctx.id ~= 4306 then return nil end
  return { { "Wuwei: SELL >= 2s", depth = 0 }, { "114 floor", "1s 94c", depth = 0 }, { "117 floor", "2s 10c", depth = 0 },
           { "uses: DE 4s", depth = 1 }, { "data 42m old", depth = 2 } } end }"""


def test_depth_tiers_budget_order_and_hint():
    rt, g, ns, _ = runtime()
    s = provide(rt, WUWEI_LIKE)
    assert s.accepted                                                                # ADR 0004 §2
    tt = g.GameTooltip
    glance = texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))
    assert glance == ["You have 23 (bank 40)", "Wuwei: SELL >= 2s", "114 floor | 1s 94c", "Shift: more"], glance
    g.MOD.shift = True
    shift = texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))
    assert shift == ["You have 23 (bank 40)", "Item level 13 · Stacks to 200", "Wuwei: SELL >= 2s", "114 floor | 1s 94c",
                     "117 floor | 2s 10c", "uses: DE 4s"], shift                     # budget overflow moved to depth 1
    g.MOD.alt = True
    alt = texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))
    assert alt[-2:] == ["data 42m old", "Item ID 4306 · Icon 132891"], alt          # IDs last (order 90)
    g.MOD.shift, g.MOD.alt = False, False
    linen = texts(g.show(tt, "Item", rt.eval("{ id = 2589 }")))
    assert linen == [], linen                                                        # nothing owned, nothing hidden: no hint
    g.AugurDB.hint = False
    assert "Shift: more" not in texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))


def test_replace_malformed_and_broken_providers():
    rt, g, ns, _ = runtime()
    provide(rt, WUWEI_LIKE)
    provide(rt, WUWEI_LIKE)                                                          # same addon+kind replaces
    assert sum(1 for p in ns.Providers.list.values() if p.addon == "Wuwei") == 1
    assert not provide(rt, '{ addon = "X", kind = "item" }').accepted                # no rows function
    assert not provide(rt, '{ addon = "X", kind = "banana", rows = function() end }').accepted
    provide(rt, '{ addon = "Broken", kind = "item", order = 20, rows = function() error("boom") end }')
    before = len(g.printed)
    for _ in range(2):
        lines = texts(g.show(g.GameTooltip, "Item", rt.eval("{ id = 4306 }")))
    assert "Wuwei: SELL >= 2s" in lines                                              # the rest still draws
    msgs = list(g.printed.values())[before:]
    assert len(msgs) == 1 and "Broken tooltip rows failed" in msgs[0], msgs          # warned once


def test_secret_ids_and_guids_never_reach_providers():
    rt, g, ns, _ = runtime()
    rt.execute('SEEN = {} EventRegistry:TriggerEvent("Augur.Provide", { addon = "Spy", kind = "item", rows = function(ctx) SEEN.id = ctx.id SEEN.n = (SEEN.n or 0) + 1 end })')
    rt.execute("SECRETS[4306] = true")
    lines = texts(g.show(g.GameTooltip, "Item", rt.eval("{ id = 4306 }")))
    assert lines == [] and g.SEEN.n == 1 and g.SEEN.id is None, lines                # ADR 0004 §4
    g.MOD.alt = True
    assert texts(g.show(g.GameTooltip, "Item", rt.eval("{ id = 4306 }"))) == []      # no ID row from a secret
    rt.execute('SECRETS["Creature-0-1-2-3-1234-99"] = true')
    assert texts(g.show(g.GameTooltip, "Unit", rt.eval('{ guid = "Creature-0-1-2-3-1234-99" }'))) == []


def test_unit_target_and_npc_id():
    rt, g, ns, _ = runtime()
    tt, data = g.GameTooltip, rt.eval('{ guid = "Creature-0-1-2-3-1234-99" }')
    assert texts(g.show(tt, "Unit", data)) == ["Target: Grunt"]
    g.TARGET.isPlayer = True
    assert texts(g.show(tt, "Unit", data)) == ["Target: |cffff5050you|r"]
    g.TARGET.isPlayer = False
    rt.execute('SECRETS["Grunt"] = true')                                             # restricted content
    assert texts(g.show(tt, "Unit", data)) == []
    rt.execute('SECRETS["Grunt"] = nil TARGET.exists = false')
    assert texts(g.show(tt, "Unit", data)) == []
    g.MOD.alt = True
    assert texts(g.show(tt, "Unit", data)) == ["NPC ID 1234"]
    assert texts(g.show(tt, "Unit", rt.eval('{ guid = "Player-1-0ABC" }'))) == []     # no NPC ID for players
    rt.execute('UNITS["Creature-0-1-2-3-1234-99"] = "nameplate1" SECRETS["nameplate1"] = true TARGET.exists = true')
    g.MOD.alt = False
    assert texts(g.show(tt, "Unit", data)) == []                                     # secret token: no target lookup
    g.MOD.alt = True
    assert texts(g.show(g.GameTooltip, "Spell", rt.eval("{ id = 7620 }"))) == ["Spell ID 7620"]
    assert texts(g.show(g.GameTooltip, "Object", rt.eval('{ guid = "GameObject-0-1-2-3-180655-7" }'))) == ["Object ID 180655"]


def test_tooltip_kinds_shopping_itemref_embedded():
    rt, g, ns, _ = runtime()
    provide(rt, WUWEI_LIKE)
    assert texts(g.show(g.ShoppingTooltip1, "Item", rt.eval("{ id = 4306 }"))) == []  # D-004
    ref = texts(g.show(g.ItemRefTooltip, "Item", rt.eval("{ id = 4306 }")))
    assert "uses: DE 4s" in ref and "Shift: more" not in ref and "data 42m old" not in ref, ref
    emb = texts(g.show(g.EmbeddedItemTooltip, "Item", rt.eval("{ id = 4306 }")))
    g.MOD.shift = True
    assert texts(g.show(g.EmbeddedItemTooltip, "Item", rt.eval("{ id = 4306 }"))) == emb  # modifiers: GameTooltip only
    assert "Shift: more" not in emb


def test_cursor_anchor_modes():
    rt, g, ns, _ = runtime()
    tt = g.GameTooltip
    g.GameTooltip_SetDefaultAnchor(tt, g.SomeButton)
    assert tt.anchor == "ANCHOR_CURSOR_RIGHT" and rt.eval("function(a, b) return rawequal(a, b) end")(tt.owner, g.SomeButton)  # default "all"
    g.SlashCmdList.AUGUR("anchor world")
    g.GameTooltip_SetDefaultAnchor(tt, g.SomeButton)
    assert tt.anchor == "ANCHOR_NONE"                                                 # frames keep Blizzard's place
    g.GameTooltip_SetDefaultAnchor(tt, g.UIParent)
    assert tt.anchor == "ANCHOR_CURSOR_RIGHT"                                         # world mouseover
    g.SlashCmdList.AUGUR("anchor off")
    g.GameTooltip_SetDefaultAnchor(tt, g.UIParent)
    assert tt.anchor == "ANCHOR_NONE"
    g.SlashCmdList.AUGUR("anchor all")
    g.GameTooltip_SetDefaultAnchor(g.EmbeddedItemTooltip, g.SomeButton)
    assert g.EmbeddedItemTooltip.anchor == "ANCHOR_NONE"                               # GameTooltip only (D-003)
    _, g2, _, _ = runtime(sv='AugurDB = { anchor = "sideways" }')
    assert g2.AugurDB.anchor == "all"                                                  # bad saved value repaired


def test_live_rebuild_on_modifier_out_of_combat():
    rt, g, ns, _ = runtime()
    tt = g.GameTooltip
    tt.shown = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    g.fire("MODIFIER_STATE_CHANGED", "RALT", 0)
    assert tt.refreshed == 2
    g.fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
    assert tt.refreshed == 2                                                          # only Shift/Alt
    g.combat = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert tt.refreshed == 2                                                          # D-005
    g.combat = False
    tt.info = False
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert tt.refreshed == 2                                                          # AddLine-built tooltip: no rebuild
    tt.info = True
    tt.shown = False
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert tt.refreshed == 2
    tt.shown = True
    g.SlashCmdList.AUGUR("live off")
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert tt.refreshed == 2


def test_orrery_rows_run_the_slash_path_and_status():
    rt, g, ns, _ = runtime()
    provide(rt, WUWEI_LIKE)
    regs = [r for r in g.REG.values() if r.e == "Orrery.Register"]
    assert len(regs) == 1 and regs[0].spec.addon == "Augur"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    before = len(g.printed)
    opts["Follow cursor"].set("world")
    assert g.AugurDB.anchor == "world" and "Follow cursor: world units only." in list(g.printed.values())[before]
    opts["Hint line when rows are hidden"].set(False)
    assert g.AugurDB.hint is False and "Hint line: off." in list(g.printed.values())[-1]
    opts["Live Shift/Alt while hovering"].set(False)
    assert g.AugurDB.live is False
    before = len(g.printed)
    opts["Print status"].run()
    status = "\n".join(list(g.printed.values())[before:])
    assert "rows from: Wuwei (item)" in status and "Augur (" not in status, status


def test_static_rules():
    _, _, _, new_globals = runtime()
    assert new_globals <= {"AugurDB", "SLASH_AUGUR1", "Augur_OnCompartmentClick"}, new_globals   # rule 5
    src = {p.name: p.read_text() for p in ROOT.glob("*.lua")}
    for name, text in src.items():
        if name != "Providers.lua":
            assert "AddTooltipPostCall" not in text, name                            # one hook site
        assert not re.search(r"GameTooltip:(SetScript|HookScript)", text), name      # never replace tooltip scripts
        assert "WuweiDB" not in text and "Prices" not in text, name                  # no reading other addons (ADR 0004)


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print(f"augur: {len(tests)} tests ok")
