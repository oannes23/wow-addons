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
  function t:GetOwner() return self.owner end
  function t:Show() self.shown = true self.showed = (self.showed or 0) + 1 end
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


def runtime(sv=None, origin_data=None):
    """origin_data: Lua source standing in for Data/Origin.lua. The real file is private and Mac-only (it may exist
    here, may not elsewhere), so a test never loads it: no Data/ file loads unless given."""
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if sv:
        rt.execute(sv)
    snap = "(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()"
    before = set(rt.eval(snap).values())
    ns = rt.table()
    toc = (ROOT / "Augur_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        if f.startswith("Data/"):
            if origin_data is not None and f == "Data/Origin.lua":
                rt.execute("return loadstring(...)", origin_data, "@" + f)("Augur", ns)
            continue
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
    assert glance == ["Item level 13", "You have 23 (bank 40)", "Wuwei: SELL >= 2s", "114 floor | 1s 94c", "Shift: more"], glance
    g.MOD.shift = True
    shift = texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))
    assert shift == ["Item level 13", "You have 23 (bank 40)", "Stacks to 200", "Wuwei: SELL >= 2s", "114 floor | 1s 94c",
                     "117 floor | 2s 10c", "uses: DE 4s"], shift                     # budget overflow moved to depth 1
    g.MOD.alt = True
    alt = texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))
    assert alt[-2:] == ["data 42m old", "Item ID 4306 · Icon 132891"], alt          # IDs last (order 90)
    g.MOD.shift, g.MOD.alt = False, False
    linen = texts(g.show(tt, "Item", rt.eval("{ id = 2589 }")))
    assert linen == ["Item level 1"], linen                                          # ilvl always; nothing hidden: no hint
    g.AugurDB.hint = False
    assert "Shift: more" not in texts(g.show(tt, "Item", rt.eval("{ id = 4306 }")))


def item_info_patch(rt):
    rt.execute("""
      local base = C_Item.GetItemInfo
      C_Item.GetItemInfo = function(id)
        if id == 7000 then return "Sword", "link", 1, 25, 20, "Weapon", "Sword", 1 end
        if id == 7001 then return "Odd", "link", 1, 0, 0, "Misc", "Junk", 1 end
        return base(id)
      end""")


def test_item_level_glance_required_level_on_shift():
    rt, g, ns, _ = runtime()
    item_info_patch(rt)
    tt = g.GameTooltip
    assert texts(g.show(tt, "Item", rt.eval("{ id = 7000 }"))) == ["Item level 25", "Shift: more"]   # glance: ilvl only
    g.MOD.shift = True
    assert texts(g.show(tt, "Item", rt.eval("{ id = 7000 }"))) == ["Item level 25", "Requires level 20"]
    assert texts(g.show(tt, "Item", rt.eval("{ id = 7001 }"))) == []                 # ilvl 0: meaningless, no row
    # Blizzard already prints an item level line: ours would repeat it
    rt.execute('ITEM_LEVEL = "Item Level %d"')
    data = rt.eval('{ id = 7000, lines = { { leftText = "Sword" }, { leftText = "Item Level 25" } } }')
    assert texts(g.show(tt, "Item", data)) == ["Requires level 20"]


POLESTAR_MOCK = """
SRC = { list = {}, asked = 0 }
Polestar = { API = { version = 1 }, Lookup = { Sources = function(kind, id, direct)
  SRC.asked = SRC.asked + 1 SRC.args = { kind, id, direct }
  if SRC.err then error("boom") end
  return SRC.list, {} end } }
"""


def origin(rt, g, shift=True, id=4306):
    g.MOD.shift = shift
    return texts(g.show(g.GameTooltip, "Item", rt.eval("{ id = %d }" % id)))


def test_origin_rows_from_polestar():
    rt, g, ns, _ = runtime()
    rt.execute(POLESTAR_MOCK)
    rt.execute("""SRC.list = {
      { type = "vendor", label = "Vendor Vic", zone = "Elwynn Forest", detail = "Vendor", available = true, price = 50 },
      { type = "drop", label = "Defias Pillager", zone = "Westfall", chance = 12.34, available = true },
      { type = "drop", label = "Gnoll", zone = "Duskwood", chance = 40, available = true },
      { type = "drop", label = "Dungeon Boss", detail = "Drop \\194\\183 The Stockade", chance = 3, available = true },
      { type = "quest", label = "A Fine Quest", zone = "Redridge", available = true },
      { type = "quest", label = "Locked Quest", available = false, why = "level", whyText = "Requires level 30" },
      { type = "world", detail = "World drop", available = true },
      { type = "craft", label = "Tailoring 150", available = true },
      { type = "sourcery", label = "Odd", available = true },
      "junk" } """)
    lines = origin(rt, g)
    i = lines.index("Source")
    assert lines[i + 1:] == [
        "World drop",
        "Drop: Gnoll (40%) · Duskwood",                  # per type, best chance first
        "Drop: Defias Pillager (12.3%) · Westfall",
        "Drop: Dungeon Boss (3%) · The Stockade",        # an instance drop: where comes from the detail text
        "Vendor: Vendor Vic · Elwynn Forest",
        "Quest reward: A Fine Quest · Redridge",
        "Quest reward: Locked Quest (Requires level 30)",
        "Crafted: Tailoring 150",
        "Odd"], lines
    assert list(g.SRC.args.values()) == ["item", 4306, True]                          # direct: no route planner
    # glance: nothing of it, but the hidden block earns the hint (ilvl, owned and the source line)
    assert origin(rt, g, shift=False) == ["Item level 13", "You have 23 (bank 40)", "Shift: more"]
    # cap per type, then "+N more"
    rt.execute('SRC.list = {} for i = 1, 8 do SRC.list[i] = { type = "drop", label = "Mob" .. i, chance = i, available = true } end')
    lines = origin(rt, g)
    assert lines[-1] == "+3 more" and lines[-2] == "Drop: Mob4 (4%)", lines[-3:]


def test_origin_retired_and_absent_and_broken():
    rt, g, ns, _ = runtime()
    rt.execute(POLESTAR_MOCK)
    rt.execute('SRC.list = { { type = "vendor", label = "V", available = false, why = "retired", whyText = "No longer obtainable" } }')
    assert origin(rt, g)[-2:] == ["Source", "No longer obtainable"]
    rt.execute("SRC.list = {}")
    assert "Source" not in origin(rt, g)                                              # nothing known: no block
    rt.execute('SRC.list = { { type = "world", available = true } } SRC.err = true')
    before = len(g.printed)
    assert "Source" not in origin(rt, g) and len(g.printed) == before                 # throws: no block, no chat line
    rt.execute("SRC.err = nil Polestar.API.version = 2")
    assert "Source" not in origin(rt, g)                                              # another API version: ignored
    rt.execute("Polestar.API.version = 1 Polestar.Lookup.Sources = nil")
    assert "Source" not in origin(rt, g)                                              # not there: ignored
    rt.execute("Polestar = nil")
    assert "Source" not in origin(rt, g) and ns.Origin.Available() is False
    rt2, g2, ns2, _ = runtime()                                                       # in combat: no Codex load
    rt2.execute(POLESTAR_MOCK)
    rt2.execute('SRC.list = { { type = "world", available = true } } combat = true')
    assert "Source" not in origin(rt2, g2) and g2.SRC.asked == 0
    rt2.execute("combat = false SECRETS[4306] = true")
    assert "Source" not in origin(rt2, g2) and g2.SRC.asked == 0                      # a secret id never reaches Polestar


ROLL_POLESTAR = """SRC.list = {}
for i = 1, 14 do SRC.list[#SRC.list + 1] = { type = "drop", label = "Barrens Mob" .. i, zone = "The Barrens", chance = 0.3, available = true } end
SRC.list[#SRC.list + 1] = { type = "drop", label = "Barrens Chief", zone = "The Barrens", chance = 5, available = true }
SRC.list[#SRC.list + 1] = { type = "drop", label = "Swamp Mob", zone = "Duskwood", chance = 1.2, available = true } """


def test_drop_rollup_zone_with_outlier():
    rt, g, ns, _ = runtime()
    rt.execute(POLESTAR_MOCK)
    rt.execute(ROLL_POLESTAR)
    lines = origin(rt, g)
    i = lines.index("Source")
    assert lines[i + 1:] == ["Drop: Barrens Chief (5%) \u00b7 The Barrens",             # exceptions first
                             "Drop: Swamp Mob (1.2%) \u00b7 Duskwood",                    # fewer than 3 in Duskwood: own row
                             "Drop: 0.3% \u00b7 The Barrens mobs (14)"], lines            # then the rollup


def test_drop_rollup_range_and_threshold():
    rt, g, ns, _ = runtime()
    rt.execute(POLESTAR_MOCK)
    rt.execute("""SRC.list = {
      { type = "drop", label = "A", zone = "Z", chance = 0.2, available = true },
      { type = "drop", label = "B", zone = "Z", chance = 0.3, available = true },
      { type = "drop", label = "C", zone = "Z", chance = 0.4, available = true },
      { type = "drop", label = "D", zone = "Z", chance = 0.05, available = true } }""")        # far below the band: own row
    lines = origin(rt, g)
    assert lines[lines.index("Source") + 1:] == ["Drop: D (0.1%) \u00b7 Z", "Drop: 0.2\u20130.4% \u00b7 Z mobs (3)"] \
        or lines[lines.index("Source") + 1:] == ["Drop: D (0%) \u00b7 Z", "Drop: 0.2\u20130.4% \u00b7 Z mobs (3)"], lines
    rt.execute("SRC.list = { SRC.list[1], SRC.list[2] }")
    lines = origin(rt, g)
    assert lines[-2:] == ["Drop: B (0.3%) \u00b7 Z", "Drop: A (0.2%) \u00b7 Z"] or lines[-2:] == ["Drop: B (0.3%) \u00b7 Z", "Drop: A (0.2%) \u00b7 Z"], lines
    assert not any("mobs" in l for l in lines), lines                                      # two mobs: no rollup
    rt.execute("""SRC.list = {
      { type = "drop", label = "A", zone = "Z", chance = 0.3 },
      { type = "drop", label = "B", zone = "Z", chance = 0.3 },
      { type = "drop", label = "C", zone = "Z" },                                          -- no chance: never rolled
      { type = "drop", label = "D", chance = 0.3 },                                        -- no zone: never rolled
      { type = "drop", label = "E", zone = "Z", chance = 0.3, available = false, why = "level", whyText = "Level 40" } }""")
    assert not any("mobs" in l for l in origin(rt, g))


def test_drop_rollup_instance_cap_and_snapshot():
    rt, g, ns, _ = runtime()
    rt.execute(POLESTAR_MOCK)
    rt.execute("""SRC.list = {}
      for i = 1, 6 do SRC.list[#SRC.list + 1] = { type = "drop", label = "Deadmine" .. i, detail = "Drop \\194\\183 The Deadmines", chance = 2, available = true } end
      for i = 1, 3 do SRC.list[#SRC.list + 1] = { type = "drop", label = "Solo" .. i, zone = "Place" .. i, chance = 10 - i, available = true } end""")
    lines = origin(rt, g)
    assert lines[-4:] == ["Drop: Solo1 (9%) \u00b7 Place1", "Drop: Solo2 (8%) \u00b7 Place2", "Drop: Solo3 (7%) \u00b7 Place3",
                          "Drop: 2% \u00b7 The Deadmines mobs (6)"], lines              # the instance rolls up the same way
    rt.execute("""for i = 4, 8 do SRC.list[#SRC.list + 1] = { type = "drop", label = "Solo" .. i, zone = "Place" .. i, chance = 10 - i, available = true } end""")
    lines = origin(rt, g)                                                                  # 8 exceptions + 1 rollup = 9 entries
    assert len([l for l in lines if l.startswith("Drop")]) == 5 and lines[-1] == "+4 more", lines
    # snapshot: omitted rows (+d|N) carry no zone, so they never join a rollup; they stay a separate "+N more"
    data = """local _, ns = ...
ns.ORIGIN_PLACES = { "The Barrens" }
ns.ORIGIN = { [4306] = "d|M1|1|0.3\\nd|M2|1|0.3\\nd|M3|1|0.3\\nd|M4|1|0.3\\nd|M5|1|0.3\\n+d|9",
              [4307] = "d|M1|1|0.3\\nd|M2|1|0.3\\n+d|9" } """
    rt2, g2, ns2, _ = runtime(origin_data=data)
    lines = origin(rt2, g2)
    assert lines[-2:] == ["Drop: 0.3% \u00b7 The Barrens mobs (5)", "+9 more"], lines
    rt2.execute("C_Item.GetItemInfo = function() end")
    lines = origin(rt2, g2, id=4307)
    assert lines[-3:] == ["Drop: M1 (0.3%) \u00b7 The Barrens", "Drop: M2 (0.3%) \u00b7 The Barrens", "+9 more"], lines


SNAPSHOT_DATA = r"""
local _, ns = ...
ns.ORIGIN_META = { polestar = "0.4.4.2", taken = "2026-12-07T00:00:00Z" }
ns.ORIGIN_PLACES = { "Westfall", "The Stockade", "Elwynn Forest" }
ns.ORIGIN = {
  [4306] = "w|1-45||\nd|Gnoll|1|40\nd|Dungeon Boss|2|3\nd|Quiet Mob||\nv|Vendor Vic|3|\nc|Tailoring 150||\n+d|3",
  [7100] = "x||",
  [7101] = "d|Mob1|1|9\nd|Mob2|1|8\nd|Mob3|1|7\nd|Mob4|1|6\nd|Mob5|1|5\n+d|4",
}
"""


def test_origin_snapshot_fallback_when_polestar_is_absent():
    rt, g, ns, _ = runtime(origin_data=SNAPSHOT_DATA)
    assert ns.Origin.Available() is False and ns.Origin.HasSnapshot() is True
    lines = origin(rt, g)
    i = [k for k, t in enumerate(lines) if t.startswith("Source")][0]
    assert lines[i] == "Source |cff808080(snapshot)|r", lines                           # marked: it may be stale
    assert lines[i + 1:] == [
        "World drop \u00b7 Level 1-45",
        "Drop: Gnoll (40%) \u00b7 Westfall",
        "Drop: Dungeon Boss (3%) \u00b7 The Stockade",
        "Drop: Quiet Mob",
        "+3 more",                                                                   # rows the file left out still count
        "Vendor: Vendor Vic \u00b7 Elwynn Forest",
        "Crafted: Tailoring 150"], lines
    assert origin(rt, g, shift=False) == ["Item level 13", "You have 23 (bank 40)", "Shift: more"]   # hint is true
    rt.execute("C_Item.GetItemInfo = function() end")                               # an item the snapshot lacks
    assert "Source" not in " ".join(origin(rt, g, id=9999))
    assert origin(rt, g, id=7100)[-2:] == ["Source |cff808080(snapshot)|r", "No longer obtainable"]
    lines = origin(rt, g, id=7101)
    assert lines[-2:] == ["Drop: 5\u20139% \u00b7 Westfall mobs (5)", "+4 more"], lines  # five similar mobs roll up; left-out count stays
    rt.execute("combat = true")
    assert "Source" not in " ".join(origin(rt, g))                                  # in combat: nothing, as for live


def test_origin_live_polestar_wins_over_the_snapshot():
    rt, g, ns, _ = runtime(origin_data=SNAPSHOT_DATA)
    rt.execute(POLESTAR_MOCK)
    rt.execute('SRC.list = { { type = "vendor", label = "Live Vendor", zone = "Elwynn Forest", available = true } }')
    lines = origin(rt, g)
    assert lines[-2:] == ["Source", "Vendor: Live Vendor \u00b7 Elwynn Forest"], lines     # no "(snapshot)", no stored rows
    rt.execute("SRC.list = {}")
    assert "Source" not in " ".join(origin(rt, g)), "live Polestar answering empty is the answer"
    rt.execute("SRC.err = true")                                                    # its call fails: the snapshot covers
    assert origin(rt, g)[-8] == "Source |cff808080(snapshot)|r"
    rt.execute("SRC.err = nil Polestar.API.version = 2")                            # other API version: ignored, snapshot
    assert "Source |cff808080(snapshot)|r" in origin(rt, g)


def test_origin_missing_data_file_is_fine():
    rt, g, ns, _ = runtime()                                                        # no Data/Origin.lua loaded
    assert ns.Origin.HasSnapshot() is False
    assert "Source" not in " ".join(origin(rt, g)) and len(g.printed) == 0
    rt2, g2, ns2, _ = runtime(origin_data='local _, ns = ... ns.ORIGIN = { [4306] = 12 }')   # malformed entry: ignored
    assert "Source" not in " ".join(origin(rt2, g2))
    assert 'Data\\Origin.lua' in (ROOT / "Augur_Forever.toc").read_text()              # in the TOC, optional by nature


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


def test_refresh_path_priority_and_debug():
    rt, g, ns, _ = runtime()
    tt = g.GameTooltip
    tt.shown = True
    rt.execute("owner = { GetName = function() return 'BagBtn' end, calls = 0 } function owner:UpdateTooltip() self.calls = self.calls + 1 end")
    tt.owner = g.owner
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert g.owner.calls == 1 and tt.refreshed == 0 and tt.showed == 1                # owner's own rebuild wins, re-shown
    assert ns.Refresh(tt) == "owner.UpdateTooltip"
    rt.execute("owner.UpdateTooltip = nil GameTooltip.UpdateTooltip = function() tipcalls = (tipcalls or 0) + 1 end")
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
    assert g.tipcalls == 1 and tt.refreshed == 0                                       # then the tooltip's own
    rt.execute("GameTooltip.UpdateTooltip = nil")
    g.fire("MODIFIER_STATE_CHANGED", "LALT", 1)
    assert tt.refreshed == 1                                                           # then RefreshData
    tt.owner = None
    assert ns.Refresh(tt) == "RefreshData"
    tt.info = False
    assert ns.Refresh(tt).startswith("none")                                           # nothing to rebuild from
    tt.info = True
    rt.execute("owner.UpdateTooltip = function() error('boom') end GameTooltip.owner = owner")
    assert ns.Refresh(tt) == "owner.UpdateTooltip (error)"                             # a broken owner never throws
    rt.execute("owner.UpdateTooltip = nil GameTooltip.owner = nil")
    # ItemRefTooltip is refreshed too
    ir = g.ItemRefTooltip
    ir.shown = True
    n = ir.refreshed
    g.fire("MODIFIER_STATE_CHANGED", "RSHIFT", 1)
    assert ir.refreshed == n + 1
    # combat and live off skip all paths
    rt.execute("owner.calls = 0 GameTooltip.owner = owner owner.UpdateTooltip = function(s) s.calls = s.calls + 1 end")
    g.combat = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert g.owner.calls == 0
    g.combat = False
    g.SlashCmdList.AUGUR("live off")
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert g.owner.calls == 0
    g.SlashCmdList.AUGUR("live on")
    # debug: default off (nothing printed), then one stamped line per modifier event
    assert g.AugurDB.debug is False
    before = len(g.printed)
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    assert len(g.printed) == before
    g.SlashCmdList.AUGUR("debug on")
    assert g.AugurDB.debug is True
    ir.shown = False
    before = len(g.printed)
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    out = list(g.printed.values())[before:]
    assert len(out) == 1 and "modifier LSHIFT 1: GameTooltip, owner BagBtn, owner.UpdateTooltip" in out[0], out
    assert re.match(r"\[\d\d:\d\d\] ", out[0]) or "date" not in rt.globals(), out
    before = len(g.printed)
    g.combat = True
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
    g.combat = False
    g.fire("MODIFIER_STATE_CHANGED", "LCTRL", 1)
    tt.shown = False
    g.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
    out = list(g.printed.values())[before:]
    assert "skipped (combat)" in out[0] and "ignored" in out[1] and "no tooltip shown" in out[2], out
    g.SlashCmdList.AUGUR("debug off")
    assert g.AugurDB.debug is False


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
