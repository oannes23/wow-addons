"""Offline harness for addons/Athanor: runs the addon in Lua 5.1 (lupa) against mocked WoW APIs.

  uv run --no-project --with lupa python tools/luatest/athanor_test.py
Covers:
- planner maths: chance and colour, ladder depth costs, fodder skill filter, vendor-first pricing;
- route choice: per-point argmin, trainer gating (scanned vs estimated learn level), disenchant steps, profit
  handling, and where a route stops;
- shopping: bag counts consumed by earlier steps;
- scans: trainer, merchant, and the craft log with its secret guard;
- profit (D-006): demand-bounded daily value, houses that don't cover the reagents, floor exits, cooldown caps;
- cooldowns (D-009): client reads with secret/charges/error guards, casts and shared categories, rows across chars;
- the shopping-list contract for Wuwei (D-010): merged fills over the visible steps;
- panel wiring and the view switch (D-007);
- a smoke run on the generated Data/Ladder.lua when present.
"""
import re
from pathlib import Path

import lupa.lua51 as lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Athanor"
FILES = ["Locales/enUS.lua", "Planner.lua", "Scan.lua", "Core.lua", "Panel.lua", "PolestarLink.lua"]

MOCK = r"""
format = string.format
printed = {}
function print(...) local t = {} for i = 1, select('#', ...) do t[#t+1] = tostring(select(i, ...)) end printed[#printed+1] = table.concat(t, " ") end
serverTime = 1795161600 -- 2026-11-20T08:00:00Z
function GetServerTime() return serverTime end
function time() return serverTime end
-- Secrets (P-017): newproxy objects whose every metamethod errors, and whose type() is the type they stand for. This
-- runs before the addon, so file-top `local type = type` captures the secret-aware type().
SECRET_S = newproxy(true); SECRET_N = newproxy(true)
for _, s in ipairs({ SECRET_S, SECRET_N }) do
  local mt = getmetatable(s)
  local function boom() error("attempt to use a secret value", 2) end
  for _, k in ipairs({ "__index", "__newindex", "__concat", "__len", "__lt", "__le", "__call", "__unm", "__add", "__sub",
                       "__mul", "__div", "__mod", "__pow", "__tostring" }) do mt[k] = boom end
end
SECRET = SECRET_S
local rawtype = type
function type(v) if rawequal(v, SECRET_S) then return "string" end if rawequal(v, SECRET_N) then return "number" end return rawtype(v) end
secretChecks, secretHits = 0, 0
function issecretvalue(v)
  secretChecks = secretChecks + 1
  local s = rawequal(v, SECRET_S) or rawequal(v, SECRET_N)
  if s then secretHits = secretHits + 1 end
  return s
end
loadedCallbacks = {}
selfLoaded = {}  -- our ADDON_LOADED fires after every file of the addon has run (as in the client)
EventUtil = { ContinueOnAddOnLoaded = function(name, fn)
  if name == "Blizzard_Professions" then loadedCallbacks[#loadedCallbacks+1] = fn else selfLoaded[#selfLoaded+1] = fn end end }
function fireSelfLoaded() for _, fn in ipairs(selfLoaded) do fn() end selfLoaded = {} end
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
bags = {}
C_Item = { GetItemCount = function(id) return bags[id] or 0 end, GetItemNameByID = function() return nil end }
-- profession state
prof = { child = { professionID = 2940, parentProfessionID = 333, skillLevel = 12, maxSkillLevel = 75 },
         base = { professionID = 333, skillLevel = 12, maxSkillLevel = 75 } }
recipes = {}  -- [id] = { learned = bool }
opened = nil
recipeCooldowns = {}  -- [spell] = { cd, isDay, charges, maxCharges } | "error" | "secret"
charName, realmName = "Me", "Realm"
function UnitName(u) if u == "player" then return charName end end
function GetNormalizedRealmName() return realmName end
foreign = {}  -- [fn name] = true | "secret" | "error": linked / guild / NPC profession views
tradeSkillReady = false
local function Foreign(fn) return function()
  local v = foreign[fn]
  if v == "error" then error("no") end
  if v == "secret" then return SECRET_N end
  return v == true
end end
C_TradeSkillUI = {
  IsTradeSkillLinked = Foreign("IsTradeSkillLinked"), IsTradeSkillGuild = Foreign("IsTradeSkillGuild"),
  IsTradeSkillGuildMember = Foreign("IsTradeSkillGuildMember"), IsNPCCrafting = Foreign("IsNPCCrafting"),
  IsTradeSkillReady = function() return tradeSkillReady end,
  GetRecipeCooldown = function(id)
    local c = recipeCooldowns[id]
    if c == "error" then error("not in this profession") end
    if c == "secret" then return SECRET_N, SECRET_N, SECRET_N, SECRET_N end
    if c then return c[1], c[2], c[3], c[4] end
    return nil, false, 0, 0
  end,
  GetChildProfessionInfo = function() return prof.child end,
  GetBaseProfessionInfo = function() return prof.base end,
  GetAllRecipeIDs = function() local t = {} for id in pairs(recipes) do t[#t+1] = id end table.sort(t) return t end,
  GetRecipeInfo = function(id) return recipes[id] end,
  OpenRecipe = function(id) opened = id end,
}
professionList = { 1, nil, nil, nil, nil }
function GetProfessions() return 1, nil end
function GetProfessionInfo(i) if i == 1 then return "Enchanting", 1, prof.base.skillLevel, 75, 0, 0, 333 end end
trainer = {}
function GetNumTrainerServices() return #trainer end
function GetTrainerServiceInfo(i) local t = trainer[i] return t.name, "available", nil, t.level end
function GetTrainerServiceSkillReq(i) local t = trainer[i] return t.skill, t.rank, true end
function GetTrainerServiceCost(i) return trainer[i].cost, true end
merchant = {}
function GetMerchantNumItems() return #merchant end
function GetMerchantItemID(i) return merchant[i].id end
C_MerchantFrame = { GetItemInfo = function(i) return merchant[i].info end }
-- Frames
local function Region() local r = { text = "" } function r:SetText(t) self.text = t end
  setmetatable(r, { __index = function() return function() end end }) return r end
function CreateFrame(kind, name)
  local f = { ev = {}, shown = true, scripts = {}, hooks = {} }
  function f:RegisterEvent(e) self.ev[e] = true end
  function f:RegisterUnitEvent(e, u) self.ev[e] = u end
  function f:SetScript(n, fn) self.scripts[n] = fn end
  function f:HookScript(n, fn) self.hooks[n] = fn end
  function f:Show() self.shown = true end
  function f:Hide() self.shown = false end
  function f:IsShown() return self.shown end
  function f:SetShown(v) self.shown = v and true or false end
  function f:CreateTexture() return Region() end
  function f:CreateFontString() return Region() end
  function f:SetText(t) self.label = t end
  setmetatable(f, { __index = function() return function() end end })
  frames = frames or {}
  frames[#frames+1] = f
  return f
end
UIParent = CreateFrame()
ProfessionsFrame = CreateFrame()
ProfessionsFrame.shown = false
SlashCmdList = {}
"""

# A tiny ladder: Enchanting 333 (rod, two bracers, a trainer chest, disenchant), Tailoring 197 (one recipe).
LADDER = r"""
local _, ns = ...
ns.LADDER = {
  generated = "g", build = "1.60.1.70959", houses = { 114, 117 }, demandDays = 3,
  prices = { [114] = "2026-11-20T05:00:00Z", [117] = "2026-11-19T08:00:00Z" },
  professions = { [333] = "Enchanting", [197] = "Tailoring", [171] = "Alchemy", [164] = "Blacksmithing", [165] = "Leatherworking" },
  de = { [114] = { 3, 500, 900, 1, 5, 800, 901, 25 }, [117] = { 1, 50, 902, 100 } },
  recipes = {
    [7421] = { p = 333, n = "Runed Copper Rod", y = 5, g = 7, gr = 10, s = "auto", l = 1, o = 6218, q = 1, r = { 6217, 1, 247786, 1 } },
    [7418] = { p = 333, n = "Enchant Bracer - Inferior Stamina", y = 20, g = 22, gr = 25, s = "auto", l = 1, r = { 247786, 1 }, t = { "Runed Copper Rod" } },
    [7420] = { p = 333, n = "Enchant Chest - Inferior Stamina", y = 70, g = 90, gr = 110, s = "trainer", r = { 10940, 1 }, t = { "Runed Copper Rod" } },
    [7428] = { p = 333, n = "Enchant Bracer - Minor Deflect", y = 80, g = 100, gr = 120, s = "auto", l = 1, r = { 10938, 1 } },
    [9999] = { p = 333, n = "Pattern Thing", y = 30, g = 40, gr = 50, s = "item", l = 20, r = { 10940, 1 } },
    [13262] = { p = 333, n = "Disenchant", y = 20, g = 40, gr = 60, s = "auto", l = 1 },
    [2387] = { p = 197, n = "Linen Cloak", y = 15, g = 22, gr = 30, s = "trainer", o = 2569, q = 1, r = { 2996, 1, 2320, 1 } },
    [18560] = { p = 197, n = "Mooncloth", y = 230, g = 240, gr = 250, s = "trainer", o = 14342, q = 1, r = { 14256, 2 }, cd = 345600 },
    [17187] = { p = 171, n = "Transmute: Arcanite", y = 275, g = 282, gr = 290, s = "item", l = 275, o = 12360, q = 1, r = { 12359, 1, 12363, 1 }, cd = 172800, cc = 310 },
    [17559] = { p = 171, n = "Transmute: Air to Fire", y = 275, g = 282, gr = 290, s = "item", l = 275, o = 7078, q = 1, r = { 7082, 1 }, cd = 86400, cc = 310 },
    [2330] = { p = 171, n = "Minor Healing Potion", y = 55, g = 65, gr = 75, s = "auto", l = 1, o = 118, q = 2, r = { 2447, 1, 765, 1, 3371, 1 } },
    [2331] = { p = 171, n = "Unknown Elixir", y = 55, g = 65, gr = 75, s = "trainer", o = 118, q = 5, r = { 3371, 1 } },
    [9998] = { p = 171, n = "Bound Elixir", y = 1, g = 5, gr = 10, s = "auto", l = 1, o = 9000, q = 1, r = { 3371, 1 } },
    -- Blacksmithing 164 (0.4.0: options, exit switches, missing recipes, Polestar). Stone profits only through the AH.
    [20001] = { p = 164, n = "Rough Grinding Stone", y = 15, g = 20, gr = 25, s = "auto", l = 1, o = 30001, q = 1, r = { 30002, 2 } },
    [20002] = { p = 164, n = "Copper Chain", y = 15, g = 20, gr = 25, s = "auto", l = 1, o = 30003, q = 1, r = { 30004, 1 } },
    [20003] = { p = 164, n = "Heavy Grinding Stone", y = 15, g = 20, gr = 25, s = "item", l = 10, pi = 30005, o = 30006, q = 1, r = { 30002, 1 } },
    [20004] = { p = 164, n = "Bronze Thing", y = 15, g = 20, gr = 25, s = "trainer", o = 30007, q = 1, r = { 30004, 2 } },
    [20005] = { p = 164, n = "Far Plans", y = 40, g = 50, gr = 60, s = "item", l = 40, pi = 30008, r = { 30004, 1 } },
    -- Leatherworking 165 (0.5.0: recipes the route buys, D-021). Base kit 100c a point; Cured Hide 20c once learned.
    [21001] = { p = 165, n = "Light Armor Kit", y = 30, g = 40, gr = 50, s = "auto", l = 1, r = { 31001, 1 } },
    [21002] = { p = 165, n = "Cured Hide", y = 30, g = 40, gr = 50, s = "item", l = 5, pi = 31010, r = { 31002, 1 } },
    [21004] = { p = 165, n = "Heavy Kit", y = 60, g = 65, gr = 70, s = "item", l = 45, pi = 31011, r = { 31001, 2 } },
  },
  items = {
    [6217] = { n = "Copper Rod", v = 124, [114] = { 1, 60 } },        -- vendor item also on the AH: never buy it there
    [247786] = { n = "Mote of Magic", v = 10 },
    [6218] = { n = "Runed Copper Rod", vs = 25, a114 = 30, c114 = 50 },
    [10940] = { n = "Strange Dust", [114] = { 1, 98, 10, 100, 50, 130 }, [117] = { 1, 240, 100, 250 }, f114 = { 5, 60, 4246, 1, 40, 70, 2584, 25 } },
    [10938] = { n = "Lesser Magic Essence", [114] = { 1, 144, 200, 150 } },
    [2996] = { n = "Bolt of Linen Cloth", [114] = { 1, 30, 100, 40 } },
    [2320] = { n = "Coarse Thread", v = 10 },
    [2569] = { n = "Linen Cloak", vs = 20, a114 = 50, c114 = 100, a117 = 90, c117 = 3, d114 = 35 },
    [14256] = { n = "Felcloth", [114] = { 4, 900 } },
    [14342] = { n = "Mooncloth", a114 = 3000, c114 = 6 },
    [12359] = { n = "Thorium Bar", [114] = { 10, 500, 50, 600 } },
    [12363] = { n = "Arcane Crystal", [114] = { 5, 3000 }, [117] = { 2, 2800 } },
    [12360] = { n = "Arcanite Bar", a114 = 5000, c114 = 9, a117 = 4500, c117 = 30 },
    [7082] = { n = "Essence of Air", [114] = { 3, 1000 } },
    [7078] = { n = "Essence of Fire", vs = 50, a114 = 600, c114 = 6 },
    [2447] = { n = "Peacebloom", [114] = { 5, 10, 40, 14 } },
    [765] = { n = "Silverleaf", [114] = { 40, 12 } },
    [3371] = { n = "Empty Vial", v = 4 },
    [118] = { n = "Minor Healing Potion", vs = 5, a114 = 20, c114 = 30, a117 = 16, c117 = 45, a116 = 99, c116 = 99 },
    [9000] = { n = "Bound Elixir", vs = 10, b = 1 },
    [30001] = { n = "Rough Grinding Stone", vs = 1, a114 = 40, c114 = 500 },
    [30002] = { n = "Rough Stone", [114] = { 100, 10 } },
    [30003] = { n = "Copper Chain", vs = 5 },
    [30004] = { n = "Copper Bar", [114] = { 100, 12 } },
    [30005] = { n = "Plans: Heavy Grinding Stone", [114] = { 2, 12000 }, [117] = { 1, 9000 } },
    [30006] = { n = "Heavy Grinding Stone", vs = 50, d114 = 70 },
    [30007] = { n = "Bronze Thing" },
    [30008] = { n = "Plans: Far" },
    [31001] = { n = "Light Leather", [114] = { 1000, 100 } },
    [31002] = { n = "Salt Hide", [114] = { 1000, 20 } },
    [31010] = { n = "Pattern: Cured Hide", [114] = { 1, 500 }, [117] = { 1, 300 } },
    [31011] = { n = "Pattern: Heavy Kit", [114] = { 2, 1000 } },
  },
}
"""


def boot(with_ladder=True, before=None):
    """`before`: Lua run after the mocks and before the addon (a Polestar mock, saved AthanorDB)."""
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if before:
        rt.execute(before)
    g = rt.globals()
    ns = rt.table()
    if with_ladder:
        rt.execute("return loadstring(...)", LADDER, "@Ladder.lua")("Athanor", ns)
    for f in FILES:
        src = (ROOT / f).read_text(encoding="utf-8")
        rt.execute("return loadstring(...)", src, "@" + f)("Athanor", ns)
    g.fireSelfLoaded()
    return rt, ns, g


def ctx(rt, **kw):
    base = {"houses": rt.table(114, 117), "learned": rt.table(), "trainer": rt.table(), "vendor": rt.table(),
            "includeTrainer": True}
    base.update(kw)
    return rt.table_from(base)


def steps_of(rt, ns, c, prof, a, b):
    steps, totals = ns.Planner.Plan(c, prof, a, b)
    out = []
    for i in range(1, len(steps) + 1):
        st = steps[i]
        out.append((st.r.n, st.__getitem__("from"), st.to, st.colour, st.how, round(st.crafts, 3), round(st.cost, 2)))
    return out, totals


def test_chance_colour_and_learn_estimate():
    rt, ns, g = boot()
    P = ns.Planner
    r = rt.table_from({"y": 70, "g": 90, "gr": 110})
    assert P.Chance(r, 69) == 1 and P.Chance(r, 70) == 1 and abs(P.Chance(r, 90) - 0.5) < 1e-9 and P.Chance(r, 110) == 0
    assert [P.Colour(r, s) for s in (69, 70, 89, 90, 110)] == ["orange", "yellow", "yellow", "green", "grey"]
    assert P.EstLearn(r) == 30 and P.EstLearn(rt.table_from({"y": 5, "g": 7, "gr": 10})) == 1


def test_ladder_cost_and_filter4():
    rt, ns, g = boot()
    P = ns.Planner
    lad = rt.table(1, 98, 10, 100, 50, 130)
    assert P.LadderCost(lad, 1) == (98, False)
    assert P.LadderCost(lad, 10) == (98 + 900, False)
    assert P.LadderCost(lad, 60) == (98 + 900 + 40 * 130 + 10 * 130, True)  # past depth: dearest price, flagged
    flat = rt.table(5, 60, 4246, 1, 40, 70, 2584, 25)
    l1, first = P.Filter4(flat, 1)
    assert list(l1.values()) == [5, 60] and first == 4246
    l2, first2 = P.Filter4(flat, 25)
    assert list(l2.values()) == [5, 60, 40, 70] and first2 == 4246
    l3, first3 = P.Filter4(rt.table(5, 60, 4246, 30), 1)
    assert len(l3) == 0 and first3 is None


def test_unit_price_vendor_first_then_cheapest_house_and_fodder():
    rt, ns, g = boot()
    P = ns.Planner
    c = ctx(rt)
    assert P.UnitPrice(c, 6217, 5)[:2] == (124, "vendor")  # AH lists it at 60c: still the vendor (trap, D-002)
    unit, src, house = P.UnitPrice(c, 10940, 1)[:3]
    assert (unit, src, house) == (98, "ah", 114)
    # an enchanter: fodder at 60c per dust beats the AH; skill gates the second fodder row
    c2 = ctx(rt, deSkill=1)
    assert P.UnitPrice(c2, 10940, 5)[:4] == (60, "de", 114, 4246)
    # 20 dust: the 5 fodder dust at 60c, then the AH book (98, 9x100, 5x130): one combined book, cheapest first
    unit, src, house, via, short = P.UnitPrice(c2, 10940, 20)
    assert unit == (5 * 60 + 98 + 9 * 100 + 5 * 130) / 20 and src == "ah" and house == 114 and not short
    # deeper than every book together (5 fodder + 50 Horde + 100 Blackwater): the rest at the dearest point, flagged
    unit, src, house, via, short = P.UnitPrice(c2, 10940, 200)
    assert short and src == "ah" and house == 117
    # merchant scan overrides: a vendor seen selling Strange Dust (it doesn't in reality; contract test)
    c3 = ctx(rt, vendor=rt.table_from({10940: 77}))
    assert P.UnitPrice(c3, 10940, 1)[:2] == (77, "vendor")
    # one house only
    c4 = ctx(rt, houses=rt.table(117))
    assert P.UnitPrice(c4, 10940, 1)[:3] == (240, "ah", 117)
    assert P.UnitPrice(c, 424242, 1) is None


def test_craft_cost_exit_and_disenchant():
    rt, ns, g = boot()
    P, Ld = ns.Planner, ns.LADDER
    c = ctx(rt)
    # rod: Copper Rod 124 (vendor) + Mote 10 (vendor) - exit 30 (x114)
    assert P.CraftCost(c, 7421, Ld.recipes[7421], 1) == 104
    # cloak: bolt 30 + thread 10 - best exit across houses (90 at 117)
    assert P.CraftCost(c, 2387, Ld.recipes[2387], 1) == -50
    assert P.CraftCost(c, 13262, Ld.recipes[13262], 1) is None  # not an enchanter
    c2 = ctx(rt, deSkill=1)
    assert P.CraftCost(c2, 13262, Ld.recipes[13262], 3) == 500  # 3 x 500 at Horde (skill-1 rows only)
    c3 = ctx(rt, deSkill=100)
    assert P.CraftCost(c3, 13262, Ld.recipes[13262], 1) == 50  # the Blackwater 100-skill row
    assert P.CraftCost(c, 7428, Ld.recipes[7428], 1) == 144


def test_plan_route_switches_and_gates():
    rt, ns, g = boot()
    c = ctx(rt)
    out, totals = steps_of(rt, ns, c, 333, 1, 25)
    # 1-9: the rod (orange to 5, then yellow), 10-24: the bracer (orange until 20, then yellow to grey 25)
    names = [(n, a, b, col) for n, a, b, col, *_ in out]
    assert names[0][0] == "Enchant Bracer - Inferior Stamina" or names[0][0] == "Runed Copper Rod", out
    assert all(s[0] != "Pattern Thing" for s in out)  # item-taught and not learned: never planned
    assert totals.reached == 25
    # costs: bracer is 10c per point while orange; rod is 104c per craft: the bracer wins everywhere it's not grey
    assert out[0][:4] == ("Enchant Bracer - Inferior Stamina", 1, 25, "orange")
    crafts = 19 + sum(1 / ((25 - s) / 5) for s in range(20, 25))
    assert abs(out[0][5] - round(crafts, 3)) < 1e-3


def test_plan_trainer_learn_level_and_known():
    rt, ns, g = boot()
    c = ctx(rt)
    out, totals = steps_of(rt, ns, c, 333, 60, 75)
    # 60-69: the chest is estimated learnable at 30 (70 - 40): learn~; Minor Deflect (auto) costs 144 vs dust 98
    assert out[0][0] == "Enchant Chest - Inferior Stamina" and out[0][4] == "learn~", out
    # a trainer visit recorded learn level 65: 60-64 has nothing else (Minor Deflect is auto: it takes over)
    c2 = ctx(rt, trainer=rt.table_from({7420: rt.table_from({"skill": 65})}))
    out2, _ = steps_of(rt, ns, c2, 333, 60, 75)
    assert out2[0][:3] == ("Enchant Bracer - Minor Deflect", 60, 65) and out2[1][0] == "Enchant Chest - Inferior Stamina"
    assert out2[1][4] == "learn"
    # known recipes say "known"; trainer recipes off -> only known/auto
    c3 = ctx(rt, includeTrainer=False, learned=rt.table_from({7420: True}))
    out3, _ = steps_of(rt, ns, c3, 333, 60, 75)
    assert out3[0][0] == "Enchant Chest - Inferior Stamina" and out3[0][4] == "known"
    c4 = ctx(rt, includeTrainer=False)
    out4, _ = steps_of(rt, ns, c4, 333, 60, 75)
    assert out4[0][0] == "Enchant Bracer - Minor Deflect"


def test_plan_disenchant_and_stop():
    rt, ns, g = boot()
    # skill 30: the cheap disenchants (Horde rows, 5s-8s) lose to Minor Deflect (auto, orange to 80, 1s44c)
    out, _ = steps_of(rt, ns, ctx(rt, deSkill=30), 333, 25, 60)
    assert out[0][0] == "Enchant Bracer - Minor Deflect", out
    # skill 100 unlocks the Blackwater fodder at 50c per disenchant: Disenchant leads until its falling chance makes
    # 50c / P dearer than the chest at orange on fodder dust (~69c): 50 / ((60 - 31) / 40) = 69.0
    out2, _ = steps_of(rt, ns, ctx(rt, deSkill=100), 333, 25, 60)
    assert out2[0][:4] == ("Disenchant", 25, 31, "yellow") and out2[0][4] == "known", out2
    assert out2[1][0] == "Enchant Chest - Inferior Stamina" and out2[1][2] == 60
    # nothing craftable: Tailoring past Linen Cloak's grey (30) -> no steps, reached stays at the start
    out3, totals3 = steps_of(rt, ns, ctx(rt), 197, 30, 40)
    assert out3 == [] and totals3.reached == 30


def test_profit_counts_once_and_prefers_fewer_crafts():
    rt, ns, g = boot()
    c = ctx(rt)
    out, totals = steps_of(rt, ns, c, 197, 15, 30)  # Linen Cloak only: -50 per craft (profit)
    assert out[0][:2] == ("Linen Cloak", 15) and out[0][3] == "yellow"
    assert totals.cost < 0


def test_shopping_uses_bags_once():
    rt, ns, g = boot()
    c = ctx(rt)
    steps, _ = ns.Planner.Plan(c, 333, 60, 75)
    g.bags = rt.table_from({10940: 7})
    used = rt.table()
    have = rt.eval("function(id) return bags[id] or 0 end")
    first = ns.Planner.Shopping(c, steps[1], have, used)
    b = first[1]
    # 60-69 orange (10 crafts) + 70-74 yellow (40/40 + 40/39 + ... = 5.27): 15.27 crafts -> 16 dust, 7 in bags
    assert b.id == 10940 and b.need == 16 and b.buy == 9 and b.src == "ah"
    again = ns.Planner.Shopping(c, steps[1], have, used)
    assert again[1].buy == 16  # the 7 in bags were taken by the first call


def test_trainer_and_merchant_scans():
    rt, ns, g = boot()
    g.trainer = rt.eval("""{ { name = "Enchant Chest - Inferior Stamina", skill = "Enchanting", rank = 70, cost = 500, level = 12 },
                             { name = "Linen Cloak", skill = "Tailoring", rank = 15, cost = 100, level = 5 },
                             { name = "Enchant Chest - Inferior Stamina", skill = "Tailoring", rank = 1, cost = 1, level = 1 },
                             { name = "Something Else", skill = "Enchanting", rank = 1, cost = 1, level = 1 } }""")
    assert ns.Scan.Trainer() == 2
    t = ns.db.trainer
    assert t[7420].skill == 70 and t[7420].cost == 500 and t[2387].skill == 15
    g.merchant = rt.eval("""{ { id = 247786, info = { price = 10, stackCount = 1, numAvailable = -1 } },
                              { id = 2320, info = { price = 50, stackCount = 5, numAvailable = -1 } },
                              { id = 10940, info = { price = 80, stackCount = 1, numAvailable = 3 } },
                              { id = 10938, info = { price = 1, stackCount = 1, numAvailable = -1, hasExtendedCost = true } },
                              { id = 555, info = { price = 9, stackCount = 1, numAvailable = -1 } } }""")
    assert ns.Scan.Merchant() == 2
    v = ns.db.vendor
    assert v[247786] == 10 and v[2320] == 10 and v[10940] is None and v[10938] is None and v[555] is None


def test_craft_log_and_secret_guard():
    rt, ns, g = boot()
    S = ns.Scan
    S.CraftBegin(7418)
    g.prof.child.skillLevel = 13
    S.CraftSucceeded("player", 7418)
    assert list(ns.db.log.values()) == ["1795161600 7418 12 13"]
    before = g.secretChecks
    S.CraftSucceeded(g.SECRET, 7418)  # secret unit: ignored before any comparison
    assert g.secretChecks > before
    S.CraftSucceeded("player", g.SECRET_N)
    S.CraftSucceeded("player", 9999)  # another spell
    S.CraftSucceeded("party1", 7418)
    assert len(ns.db.log) == 1
    S.CraftSucceeded("player", 7418)  # Create All: the next cast starts from 13
    assert ns.db.log[2] == "1795161600 7418 13 13"


def test_state_and_panel():
    rt, ns, g = boot()
    g.recipes = rt.eval("{ [7418] = { learned = true }, [7420] = { learned = false } }")
    s = ns.Scan.State()
    assert s.prof == 333 and s.skill == 12 and s.max == 75 and s.learned[7418] and not s.learned[7420] and s.enchanting == 12
    # the panel appears with the profession window and hides with it
    for fn in list(g.loadedCallbacks.values()):
        fn()
    pf = g.ProfessionsFrame
    assert pf.hooks.OnShow and pf.hooks.OnHide
    pf.shown = True
    pf.hooks.OnShow()
    f = ns.Panel.frame
    assert f.shown and "Athanor · Enchanting 12 / 75" in f.h1.text, f.h1.text
    assert "To 75" in f.h2.text or "stops at" in f.h2.text, f.h2.text
    assert "Horde 3h" in f.h3.text and "Blackwater 1d" in f.h3.text, f.h3.text
    row = f.steps[1]
    assert "Enchant Bracer - Inferior Stamina" in row.a.text and "Mote of Magic" in row.b.text and "vendor" in row.b.text, (row.a.text, row.b.text)
    assert "needs Runed Copper Rod" in row.b.text
    row.button.scripts.OnClick()
    assert g.opened == 7418
    pf.hooks.OnHide()
    assert not f.shown
    # slash toggles off; reopening keeps it hidden
    g.SlashCmdList.ATHANOR("")
    pf.hooks.OnShow()
    assert not f.shown
    g.SlashCmdList.ATHANOR("")
    assert f.shown
    # target
    g.SlashCmdList.ATHANOR("target 30")
    assert ns.db.target[333] == 30 and "To 30" in f.h2.text, f.h2.text
    g.SlashCmdList.ATHANOR("house blackwater")
    assert ns.db.house == 117 and "Blackwater" in printed_last(g)


def test_exit_demand_cap_and_trainer_seen():
    rt, ns, g = boot()
    P = ns.Planner
    # Linen Cloak: Blackwater 90 for 3 units, Horde 50 for 100, vendor 20; DE 35 only for an enchanter
    assert P.Exit(ctx(rt), 2569, 1) == 90
    assert abs(P.Exit(ctx(rt), 2569, 10) - (3 * 90 + 7 * 50) / 10) < 1e-9
    assert abs(P.Exit(ctx(rt), 2569, 200) - (3 * 90 + 100 * 50 + 97 * 20) / 200) < 1e-9
    assert abs(P.Exit(ctx(rt, deSkill=50), 2569, 200) - (3 * 90 + 100 * 50 + 97 * 35) / 200) < 1e-9
    # D-022: the buy houses no longer limit where a product sells; the per-house selling switches do
    assert P.Exit(ctx(rt, houses=rt.table(117)), 2569, 5) == (3 * 90 + 2 * 50) / 5
    assert P.Exit(ctx(rt, exits=rt.table_from({"ah114": False})), 2569, 5) == (3 * 90 + 2 * 20) / 5
    assert P.Exit(ctx(rt, exits=rt.table_from({"ah117": False})), 2569, 5) == 50
    # a trainer seen up to 75 that didn't list the chest (est. learn 30): not a trainer recipe
    c = ctx(rt, trainerSeen=rt.table_from({333: 75}))
    out, _ = steps_of(rt, ns, c, 333, 60, 75)
    assert all(o[0] != "Enchant Chest - Inferior Stamina" for o in out), out
    # seen only to 20: the chest (est. 30) may still come from a higher trainer
    c2 = ctx(rt, trainerSeen=rt.table_from({333: 20}))
    out2, _ = steps_of(rt, ns, c2, 333, 60, 75)
    assert out2[0][0] == "Enchant Chest - Inferior Stamina"
    # the trainer scan records how far it saw
    g.trainer = rt.eval('{ { name = "Linen Cloak", skill = "Tailoring", rank = 15, cost = 100, level = 5 } }')
    ns.Scan.Trainer()
    assert ns.db.trainerSeen[197] == 15


def test_fills_split_the_book_and_short_goes_to_the_dearest():
    rt, ns, g = boot()
    P = ns.Planner
    fills, cost, short = P.Fills(ctx(rt), 10940, 9)[:3]
    got = [(f.u, f.p, f.src, f.house, f.via) for f in fills.values()]
    assert got == [(1, 98, "ah", 114, None), (8, 100, "ah", 114, None)] and cost == 898 and not short
    fills, cost, short = P.Fills(ctx(rt, deSkill=1), 10940, 200)[:3]
    got = [(f.u, f.p, f.src, f.house, f.via) for f in fills.values()]
    assert short and sum(x[0] for x in got) == 200, got
    assert got[0] == (5, 60, "de", 114, 4246) and got[-1] == (99 + 45, 250, "ah", 117, None), got  # the rest at BW 250
    assert cost == 5 * 60 + 98 + 9 * 100 + 40 * 130 + 240 + 144 * 250
    fills = P.Fills(ctx(rt), 3371, 7)[0]
    assert [(f.u, f.p, f.src, f.house) for f in fills.values()] == [(7, 4, "vendor", None)]
    assert P.Fills(ctx(rt), 424242, 1) is None


def alch(rt, **kw):
    return ctx(rt, learned=rt.table_from({17187: True, 17559: True}), **kw)


def test_profit_value_best_quantity_houses_floor_and_cooldown():
    rt, ns, g = boot()
    P, Ld = ns.Planner, ns.LADDER
    R = Ld.recipes
    # Minor Healing Potion makes 2: Horde pays 20 for 10 units a day, Blackwater 16 for 15 (c / 3 days), the floor is
    # vendor 5. Reagents per craft: Peacebloom (5@10 then 14), Silverleaf 12, vial 4. Breakpoints: 1, 5 (Horde full),
    # 12.5 (both full), 40 (supply). 12.5 crafts: 10x20 + 15x16 - (50 + 7.5x14 + 12.5x12 + 12.5x4) = 85, the best
    v = P.Value(alch(rt), 2330, R[2330])
    assert v.how == "ah" and v.house == 114 and v.bound and not v.clamped and abs(v.crafts - 12.5) < 1e-9, v.crafts
    assert abs(v.perDay - 85) < 1e-9 and abs(v.perCraft - 85 / 12.5) < 1e-9, v.perDay
    assert [(x.house, x.u) for x in v.sales.values()] == [(114, 10), (117, 15)]
    # a 6c vial: 5 crafts and 12.5 crafts both net 60 (Blackwater's extra crafts break even): the fewer crafts win
    v = P.Value(alch(rt, vendor=rt.table_from({3371: 6})), 2330, R[2330])
    assert abs(v.crafts - 5) < 1e-9 and abs(v.perDay - 60) < 1e-9, (v.crafts, v.perDay)
    # a steep Peacebloom book (5@10, then 100): the old whole-day pricing dropped the potion; 5 crafts still net 70
    Ld["items"][2447][114] = rt.table(5, 10, 40, 100)
    v = P.Value(alch(rt), 2330, R[2330])
    assert abs(v.crafts - 5) < 1e-9 and abs(v.perDay - 70) < 1e-9 and v.perCraft == 14, (v.crafts, v.perDay)
    # only 3 cheap Peacebloom: the reagent book's step (3) is the best quantity, below any house's capacity
    Ld["items"][2447][114] = rt.table(3, 10, 40, 100)
    v = P.Value(alch(rt), 2330, R[2330])
    assert abs(v.crafts - 3) < 1e-9 and abs(v.perDay - (120 - 78)) < 1e-9, (v.crafts, v.perDay)
    Ld["items"][2447][114] = rt.table(5, 10, 40, 14)
    # an enchanter's disenchant floor (18) beats Blackwater (16): Blackwater drops out, and the floor still takes what
    # Horde can't (36 per craft against 26-30 of reagents): 40 crafts (the Silverleaf supply), 10 units at Horde
    Ld["items"][118].d117 = 18
    v = P.Value(alch(rt, deSkill=100), 2330, R[2330])
    assert abs(v.crafts - 40) < 1e-9 and abs(v.perDay - (10 * 20 + 70 * 18 - (50 + 35 * 14 + 40 * 12 + 40 * 4))) < 1e-9, (v.crafts, v.perDay)
    assert [(x.house, x.how, x.u) for x in v.sales.values()] == [(114, None, 10), (None, "de", 70)]
    Ld["items"][118].d117 = None
    # only 3 Silverleaf listed: 3 crafts a day, whatever the demand
    Ld["items"][765][114] = rt.table(3, 12)
    v = P.Value(alch(rt), 2330, R[2330])
    assert abs(v.crafts - 3) < 1e-9 and abs(v.perCraft - (120 / 3 - 26)) < 1e-9 and v.house == 114, (v.crafts, v.perCraft)
    assert P.Supply(alch(rt), 765) == 3 and P.Supply(alch(rt), 3371) == float("inf") and P.Supply(alch(rt), 424242) == 0
    Ld["items"][765][114] = rt.table(40, 12)
    # Arcanite: a 2-day cooldown allows half a craft a day; 1 craft's reagents (Thorium 500 + Crystal 2800 at BW)
    v = P.Value(alch(rt), 17187, R[17187])
    assert abs(v.crafts - 0.5) < 1e-9 and v.perCraft == 5000 - 3300 and v.perDay == 850 and v.house == 114
    # a BoP output (no AH exit) with vendor reagents: the vendor takes all, so DAY_CRAFTS clamps it ("100+")
    v = P.Value(alch(rt), 9998, R[9998])
    assert v.how == "vendor" and v.house is None and not v.bound and v.perCraft == 6 and v.crafts == 100 and v.clamped
    # enchants have no output item: no value
    assert P.Value(ctx(rt), 7418, R[7418]) is None


def test_profits_rank_known_recipes_only():
    rt, ns, g = boot()
    P = ns.Planner
    names = [v.r.n for v in P.Profits(alch(rt), 171).values()]
    # Air to Fire loses (1000 for a 600 sale); Unknown Elixir would win but isn't learned; auto recipes count as known
    assert names == ["Transmute: Arcanite", "Bound Elixir", "Minor Healing Potion"], names
    names2 = [v.r.n for v in P.Profits(ctx(rt, learned=rt.table_from({2331: True})), 171).values()]
    assert names2[0] == "Unknown Elixir" and "Transmute: Arcanite" not in names2, names2
    assert len(P.Profits(ctx(rt), 333)) == 0  # Enchanting: enchants have no output, the rod loses
    # one craft's value for the cooldown view, losses included
    val, house, how = P.OneCraft(ctx(rt), ns.LADDER.recipes[17559])
    assert (val, house, how) == (600 - 1000, 114, "ah")
    assert P.OneCraft(ctx(rt), ns.LADDER.recipes[18560]) == (3000 - 1800, 114, "ah")
    assert P.OneCraft(ctx(rt), ns.LADDER.recipes[9998]) == (6, None, "vendor")
    ns.LADDER["items"][7078].d114 = 700  # an enchanter's disenchant beats the AH's 600: the floor is the exit
    assert P.OneCraft(ctx(rt, deSkill=300), ns.LADDER.recipes[17559]) == (700 - 1000, None, "de")


def test_profit_rows_label_clamp_and_every_house():
    rt, ns, g = boot()
    rows, n = ns.Panel.ProfitRows(alch(rt), rt.table_from({"prof": 171}))
    assert n == 3
    assert "Bound Elixir" in rows[2].a and "100+ crafts" in rows[2].a and "no AH demand" in rows[2].a, rows[2].a
    assert "sell: vendor (BoP)" in rows[2].b, rows[2].b
    assert "Minor Healing Potion" in rows[3].a and "12.5 crafts" in rows[3].a, rows[3].a
    assert "sell: Horde, Blackwater" in rows[3].b, rows[3].b  # every house that takes a share


def test_cooldown_reads_casts_and_categories():
    rt, ns, g = boot()
    S = ns.Scan
    now = g.serverTime
    learned = rt.table_from({17187: True, 17559: True, 2330: True, 18560: True})
    g.recipeCooldowns = rt.eval("{ [17187] = { 3600, false, 0, 0 } }")
    assert S.Cooldowns(171, learned) == 2  # Mooncloth is Tailoring: not this profession; the potion has no cooldown
    me = ns.db.chars["Me-Realm"]
    assert me.name == "Me" and me.cd[17187] == now + 3600 and me.cd[17559] == now and me.cd[18560] is None
    assert me.cd[2330] is None
    # charges left: ready even with a cooldown running; a secret or a failing read changes nothing
    g.recipeCooldowns = rt.eval('{ [17187] = { 500, false, 1, 2 }, [17559] = "secret" }')
    before = g.secretHits
    S.Cooldowns(171, learned)
    assert me.cd[17187] == now and me.cd[17559] == now and g.secretHits > before  # the secret itself was tested
    g.recipeCooldowns = rt.eval('{ [17187] = { nil, false, SECRET_N, 2 } }')  # only `charges` is secret: never compared
    S.Cooldowns(171, learned)
    assert me.cd[17187] == now
    g.recipeCooldowns = rt.eval('{ [17187] = "error", [17559] = { 60, false, 0, 0 } }')
    S.Cooldowns(171, learned)
    assert me.cd[17187] == now and me.cd[17559] == now + 60
    # Tailoring: Mooncloth known; unreadable at first -> -1
    g.recipeCooldowns = rt.eval('{ [18560] = "error" }')
    S.Cooldowns(197, learned)
    assert me.cd[18560] == -1
    # a cast: Air to Fire 1 day; Arcanite shares category 310 -> also a day; Mooncloth (own cooldown) untouched
    S.CraftSucceeded("player", 17559)
    assert me.cd[17559] == now + 86400 and me.cd[17187] == now + 86400 and me.cd[18560] == -1
    S.CraftSucceeded("party1", 18560)  # someone else's cast
    assert me.cd[18560] == -1
    # the client says "ready" right after the cast (not caught up): the cast stands for CAST_GRACE seconds; the API
    # has shown numbers this session, so after that the read counts
    g.recipeCooldowns = rt.table()
    S.Cooldowns(171, learned)
    assert me.cd[17559] == now + 86400
    g.serverTime = now + 11
    S.Cooldowns(171, learned)
    assert me.cd[17559] == now + 11 and me.cd[17187] == now + 11
    # prune: Air to Fire unlearned (missing from a non-empty list) is dropped; an empty list prunes nothing
    S.Cooldowns(171, rt.table_from({17187: True}))
    assert me.cd[17559] is None and me.cd[17187] == now + 11 and me.cd[18560] == -1
    S.Cooldowns(171, rt.table())
    assert me.cd[17187] == now + 11
    # a secret name or realm, or no realm: nothing recorded under any key
    g.charName = g.SECRET_S
    before = g.secretHits
    assert S.CharKey() is None and g.secretHits > before
    S.CraftSucceeded("player", 17187)
    assert len(list(ns.db.chars.keys())) == 1 and me.cd[17187] == now + 11
    g.charName, g.realmName = "Me", g.SECRET_S
    assert S.CharKey() is None
    g.realmName = None
    assert S.CharKey() is None
    g.realmName = "Realm"
    assert S.CharKey() == ("Me-Realm", "Me", "Realm")


def test_bare_ready_read_needs_trust():
    rt, ns, g = boot()
    S = ns.Scan
    now = g.serverTime
    learned = rt.table_from({17559: True})
    S.CraftSucceeded("player", 17559)  # cast fallback: a day
    me = ns.db.chars["Me-Realm"]
    g.serverTime = now + 60
    g.recipeCooldowns = rt.table()  # nil: "ready", but the API never returned a number this session
    S.Cooldowns(171, learned)
    assert me.cd[17559] == now + 86400  # kept: a bare nil can't erase the cast
    g.tradeSkillReady = True  # the profession's data is loaded: the nil counts
    S.Cooldowns(171, learned)
    assert me.cd[17559] == now + 60
    S.CraftSucceeded("player", 17559)
    g.tradeSkillReady = False
    g.recipeCooldowns = rt.eval("{ [17559] = { 3000, false, 0, 0 } }")  # a number always counts, also shortening
    S.Cooldowns(171, learned)
    assert me.cd[17559] == now + 60 + 3000


def test_foreign_profession_views_write_nothing():
    rt, ns, g = boot()
    S = ns.Scan
    g.recipes = rt.eval("{ [7418] = { learned = true } }")
    for fn in list(g.loadedCallbacks.values()):
        fn()
    for kind in ("IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember", "IsNPCCrafting"):
        g.foreign = rt.table_from({kind: True})
        assert S.State().foreign, kind
    g.foreign = rt.table_from({"IsTradeSkillLinked": "secret", "IsNPCCrafting": "error"})
    before = g.secretHits
    assert not S.State().foreign and g.secretHits > before  # a secret (tested, never compared) or failing answer is no evidence
    # your own Enchanting first: the panel remembers it for bag-driven shopping updates
    g.foreign = rt.table()
    g.ProfessionsFrame.shown = True
    g.ProfessionsFrame.hooks.OnShow()
    assert ns.db.shopping.prof == 333
    ns.db.shopping = None
    g.foreign = rt.table_from({"IsTradeSkillLinked": True})
    g.prof.child = rt.table_from({"professionID": 171, "skillLevel": 280, "maxSkillLevel": 300})
    g.prof.base = g.prof.child
    g.recipes = rt.eval("{ [17187] = { learned = true } }")
    g.recipeCooldowns = rt.eval("{ [17187] = { 7200, false, 0, 0 } }")
    S.frame.scripts.OnEvent(None, "TRADE_SKILL_LIST_UPDATE")
    assert ns.db.chars["Me-Realm"] is None  # no cooldowns read from someone else's list
    pf = g.ProfessionsFrame
    pf.shown = True
    pf.hooks.OnShow()
    assert ns.db.shopping is None  # no shopping list
    S.CraftBegin(17187)
    S.CraftSucceeded("player", 17187)
    assert len(ns.db.log) == 0 and ns.db.chars["Me-Realm"] is None  # no craft log, no cooldown cast
    # close the linked view and buy something: the list is rebuilt from your own last profession, not the linked one
    pf.hooks.OnHide()
    bagframe = [fr for fr in g.frames.values() if fr.ev["BAG_UPDATE_DELAYED"]][0]
    bagframe.scripts.OnEvent(None, "BAG_UPDATE_DELAYED")
    assert ns.db.shopping is not None and ns.db.shopping.prof == 333


def test_cooldown_rows_one_per_category_and_print_all():
    rt, ns, g = boot()
    now = g.serverTime
    ns.db.chars = rt.eval(f"""{{ ["Me-Realm"] = {{ name = "Me", realm = "Realm", cd = {{ [17187] = {now + 7200}, [17559] = {now + 3600} }} }},
                                ["Alt-Realm"] = {{ name = "Alt", realm = "Realm", cd = {{ [18560] = {now - 5} }} }},
                                ["Odd-Realm"] = {{ name = "Odd", realm = "Realm", cd = {{ [18560] = -1 }} }} }}""")
    state = rt.table_from({"prof": 171})
    ns.LADDER["items"][7078].a114 = 9000  # Air to Fire (spell id after Arcanite) is today's best of the category
    rows, n, ready = ns.Panel.CooldownRows(ctx(rt), state, 9)
    assert "Transmute: Air to Fire (+1 sharing it)" in rows[2].a and rows[2].spell == 17559, rows[2].a
    ns.LADDER["items"][7078].a114 = 600
    rows, n, ready = ns.Panel.CooldownRows(ctx(rt), state, 9)
    assert n == 3 and ready == 1, (n, ready)  # Me's two transmutes are one cooldown (category 310)
    a = [rows[i].a for i in range(1, 4)]
    assert "Alt" in a[0] and "Mooncloth" in a[0] and "ready" in a[0], a
    # the category's latest time, its best craft today (Arcanite 1700 beats Air to Fire's loss)
    assert "Me" in a[1] and "Transmute: Arcanite (+1 sharing it)" in a[1] and "in 2h 0m" in a[1], a
    assert "today +17s" in rows[2].b, rows[2].b
    assert "Odd" in a[2] and "unreadable" in a[2], a
    assert rows[1].spell is None and rows[2].spell == 17187 and rows[3].spell is None  # Open: mine, open profession
    rows, _, _ = ns.Panel.CooldownRows(ctx(rt), rt.table_from({"prof": 197}), 9)
    assert all(rows[i].spell is None for i in range(1, 4))
    # more than 9: the panel shows 9 and says how many more; /athanor cd prints every one
    for i in range(12):
        ns.db.chars[f"Alt{i}-Realm"] = rt.eval(f'{{ name = "Alt{i}", realm = "Realm", cd = {{ [18560] = {now + 60 * (i + 1)} }} }}')
    rows, n, _ = ns.Panel.CooldownRows(ctx(rt), state, 9)
    assert len(rows) == 9 and n == 15
    for fn in list(g.loadedCallbacks.values()):
        fn()
    g.ProfessionsFrame.shown = True
    g.ProfessionsFrame.hooks.OnShow()
    ns.Panel.SetView("cooldowns")
    assert "+6 more: /athanor cd" in ns.Panel.frame.h2.text, ns.Panel.frame.h2.text
    before = len(g.printed)
    g.SlashCmdList.ATHANOR("cd")
    assert len(g.printed) - before == 15
    g.SlashCmdList.ATHANOR("cd forget alt")
    assert ns.db.chars["Alt-Realm"] is None and ns.db.chars["Alt0-Realm"] is not None
    g.SlashCmdList.ATHANOR("cd forget ALT3-realm")
    assert ns.db.chars["Alt3-Realm"] is None


def test_shopping_list_contract():
    rt, ns, g = boot()
    P, Pa = ns.Planner, ns.Panel
    have = rt.eval("function(id) return bags[id] or 0 end")
    c = ctx(rt)
    steps, _ = P.Plan(c, 333, 60, 75)
    st = steps[1]  # the chest: 16 Strange Dust
    g.bags = rt.table_from({10940: 7})
    two = rt.table(st, st)
    items = Pa.ShoppingList(c, two, have, 9)
    got = [(e.id, e.qty, e.src, e.house, e.via) for e in items.values()]
    assert got == [(10940, 9 + 16, "ah", 114, None)], got  # summed over steps, bags once, one walk of the book
    assert [(e.qty) for e in Pa.ShoppingList(c, two, have, 1).values()] == [9]  # visible steps only
    # past Horde's 50: the rest at Blackwater, a separate entry (same src, other house)
    five = rt.table(st, st, st, st, st)
    got = [(e.id, e.qty, e.src, e.house) for e in Pa.ShoppingList(c, five, have, 9).values()]
    assert got == [(10940, 50, "ah", 114), (10940, 9 + 4 * 16 - 50, "ah", 117)], got
    # an enchanter: the 5 fodder dust first, then the AH. The fodder's yield is unknown: it can't be counted in
    # fodder items, so its dust is listed as "ah" with no house (buy dust anywhere)
    items = Pa.ShoppingList(ctx(rt, deSkill=1), two, have, 9)
    got = [(e.id, e.qty, e.src, e.house, e.via) for e in items.values()]
    assert got == [(10940, 5, "ah", None, None), (10940, 20, "ah", 114, None)], got
    # with a yield: a "de" qty counts fodder items to buy (5 dust at 2.5 per disenchant -> 2)
    ns.LADDER["items"][4246] = rt.eval("{ n = 'Fodder Gloves', y = { 10938, 30, 10940, 250 } }")
    items = Pa.ShoppingList(ctx(rt, deSkill=1), two, have, 9)
    assert [(e.qty, e.src, e.via) for e in items.values()] == [(2, "de", 4246), (20, "ah", None)]
    # all in bags: nothing to buy; vendor reagents carry no house; an unpriced item is "ah" with no house
    g.bags = rt.table_from({10940: 99})
    assert len(Pa.ShoppingList(c, two, have, 9)) == 0
    bracer, _ = P.Plan(c, 333, 1, 25)
    got = [(e.id, e.src, e.house) for e in Pa.ShoppingList(c, bracer, have, 9).values()]
    assert got == [(247786, "vendor", None)], got
    odd = rt.eval("{ { spell = 1, crafts = 3, r = { r = { 424242, 2 } } } }")
    got = [(e.id, e.qty, e.src, e.house) for e in Pa.ShoppingList(c, odd, have, 9).values()]
    assert got == [(424242, 6, "ah", None)], got
    de = rt.eval("{ { spell = 13262, crafts = 4, r = {} } }")
    assert len(Pa.ShoppingList(c, de, have, 9)) == 0  # disenchant steps: fodder is a choice, not a reagent


def test_shopping_list_end_to_end_through_wuwei_shop():
    """Athanor writes AthanorDB.shopping; Wuwei's Shop.Read/Build (addons/Wuwei/Shop.lua) reads it."""
    shop_src = ROOT.parent / "Wuwei" / "Shop.lua"
    if not shop_src.exists():
        print("skip: no addons/Wuwei/Shop.lua")
        return
    rt, ns, g = boot()
    ns.LADDER["items"][4246] = rt.eval("{ n = 'Fodder Gloves', y = { 10940, 250 } }")
    for fn in list(g.loadedCallbacks.values()):
        fn()
    g.bags = rt.table_from({10940: 7})
    ns.db.target[333] = 75
    g.prof.child.skillLevel, g.prof.base.skillLevel = 60, 60
    g.ProfessionsFrame.shown = True
    g.ProfessionsFrame.hooks.OnShow()
    sh = ns.db.shopping
    assert sh.char == "Me-Realm" and sh.prof == 333 and sh.name == "Enchanting"
    wns = rt.eval("{ L = setmetatable({}, { __index = function(_, k) return k end }), Plan = { Colorize = function(a, b) return b end } }")
    rt.execute("return loadstring(...)", shop_src.read_text(encoding="utf-8"), "@Shop.lua")("Wuwei", wns)
    lst = wns.Shop.Read(ns.db)
    mine = [(e.id, e.qty, e.house, e.src, e.via) for e in sh["items"].values()]
    theirs = [(e.id, e.qty, e.house, e.src, e.via) for e in lst["items"].values()]
    assert mine == theirs and len(mine) > 0, (mine, theirs)  # every field survives Wuwei's sanitizer
    res = wns.Shop.Build(lst, 114)
    here = [e for e in mine if e[3] != "vendor" and e[2] in (None, 114)]
    want = {}
    for e in here:  # what Wuwei should search for at Horde: the fodder for "de", the item otherwise, quantities summed
        buy = e[4] if e[3] == "de" else e[0]
        want[buy] = want.get(buy, 0) + e[1]
    got = {r.id: int(re.match(r"x(\d+)", r.rule).group(1)) for r in res.rows.values()}
    assert res.here == len(here) and got == want and any(e[3] == "de" for e in here), (got, want, mine)


def test_panel_views_and_shopping_write():
    rt, ns, g = boot()
    g.prof.child = rt.table_from({"professionID": 171, "skillLevel": 280, "maxSkillLevel": 300})
    g.prof.base = rt.table_from({"professionID": 171, "skillLevel": 280, "maxSkillLevel": 300})
    g.recipes = rt.eval("{ [17187] = { learned = true }, [17559] = { learned = true }, [2330] = { learned = true } }")
    g.recipeCooldowns = rt.eval("{ [17187] = { 7200, false, 0, 0 } }")
    for fn in list(g.loadedCallbacks.values()):
        fn()
    ns.Scan.frame.scripts.OnEvent(None, "TRADE_SKILL_LIST_UPDATE")  # reads the cooldowns of the open profession
    assert ns.db.chars["Me-Realm"].cd[17187] == g.serverTime + 7200
    pf = g.ProfessionsFrame
    pf.shown = True
    pf.hooks.OnShow()
    f = ns.Panel.frame
    assert ns.Panel.View() == "route" and "Alchemy 280 / 300" in f.h1.text
    shop = ns.db.shopping
    assert shop.at == g.serverTime and shop.prof == 171 and shop.name == "Alchemy" and shop.char == "Me-Realm"
    f.tabs.profit.scripts.OnClick()
    assert ns.db.view == "profit" and "Profit: 3 known" in f.h2.text, f.h2.text
    row = f.steps[1]
    assert "Transmute: Arcanite" in row.a.text and "cooldown 2d 0h" in row.b.text and "Arcane Crystal (Blackwater)" in row.b.text, (row.a.text, row.b.text)
    row.button.scripts.OnClick()
    assert g.opened == 17187
    g.SlashCmdList.ATHANOR("view cooldowns")
    assert ns.db.view == "cooldowns" and "Cooldowns: 0 ready of 1" in f.h2.text, f.h2.text  # the two transmutes: one cooldown
    g.SlashCmdList.ATHANOR("view nonsense")
    assert ns.db.view == "cooldowns"
    # the window closes; buying (a bag change) still rewrites the shopping list from the last own state
    pf.hooks.OnHide()
    ns.db.shopping = None
    g.serverTime = g.serverTime + 30
    bagframe = [fr for fr in g.frames.values() if fr.ev["BAG_UPDATE_DELAYED"]][0]
    bagframe.scripts.OnEvent(None, "BAG_UPDATE_DELAYED")
    assert ns.db.shopping is not None and ns.db.shopping.at == g.serverTime and ns.db.shopping.prof == 171


def printed_last(g):
    return g.printed[len(g.printed)]


def test_orrery_menu_runs_the_slash_paths():
    rt, ns, g = boot()
    regs = list(g.REG.values())
    assert len(regs) == 1 and regs[0].e == "Orrery.Register" and regs[0].spec.addon == "Athanor"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    assert list(opts) == ["Panel", "View", "Buying at", "Plan with trainer recipes", "Plan with recipes to buy",
                          "Sell at the Horde AH", "Sell at the Blackwater AH",
                          "Disenchant products", "Sell products to vendors", "Plan to your skill cap",
                          "Print cooldowns"], list(opts)  # no "Route in Polestar" without Polestar (D-020)
    db = ns.db
    assert opts["Panel"].get() is True and opts["View"].get() == "route" and opts["Buying at"].get() == "both"
    opts["Panel"].set(False)
    assert db.shown is False and printed_last(g).endswith("panel off")      # same line as bare /athanor
    opts["Panel"].set(False)
    assert db.shown is False                                                # set is absolute, not a toggle
    opts["Panel"].set(True)
    assert db.shown is True and printed_last(g).endswith("panel on")
    opts["View"].set("profit")
    assert db.view == "profit"
    opts["Buying at"].set("blackwater")
    assert db.house == 117 and "Blackwater" in printed_last(g) and opts["Buying at"].get() == "blackwater"
    opts["Buying at"].set("horde")
    assert db.house == 114 and opts["Buying at"].get() == "horde"
    opts["Plan with trainer recipes"].set(False)
    assert db.includeTrainer is False and "known recipes only" in printed_last(g)
    opts["Plan with trainer recipes"].set(True)
    assert db.includeTrainer is True and "with trainer recipes" in printed_last(g)
    g.recipes = rt.eval("{ [7418] = { learned = true } }")
    db.target[333] = 30
    opts["Plan to your skill cap"].run()
    assert db.target[333] is None and "your cap" in printed_last(g)
    n = len(g.printed)
    opts["Print cooldowns"].run()
    assert len(g.printed) > n                                               # cd prints even with nothing recorded
    n = len(g.printed)
    regs[0].spec.open()                                                     # = the compartment click
    assert db.shown is False and len(g.printed) == n + 1


def test_generated_ladder_smoke():
    path = ROOT / "Data" / "Ladder.lua"
    if not path.exists():
        print("skip: no generated Data/Ladder.lua")
        return
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    ns = rt.table()
    rt.execute("return loadstring(...)", path.read_text(encoding="utf-8"), "@Ladder.lua")("Athanor", ns)
    for f in FILES:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(encoding="utf-8"), "@" + f)("Athanor", ns)
    Ld = ns.LADDER
    report = []
    for prof in (333, 197, 171, 164, 165, 202, 186, 185, 129):
        c = ctx(rt, deSkill=300 if prof == 333 else None)
        steps, totals = ns.Planner.Plan(c, prof, 1, 300)
        assert len(steps) > 0, prof
        report.append(f"{Ld.professions[prof]} reaches {totals.reached} in {len(steps)} steps, ~{int(totals.crafts)} crafts, "
                      f"{ns.Planner.Money(totals.cost)}")
    print("generated ladder:", "; ".join(report))
    # profit, cooldown and shopping paths run on the real ladder without errors (every recipe treated as known)
    have = rt.eval("function() return 0 end")
    nprof, ncd = 0, 0
    for prof in (333, 197, 171, 164, 165, 202, 186, 185, 129):
        learned = rt.table_from({k: True for k, r in Ld.recipes.items() if r.p == prof})
        c = ctx(rt, learned=learned, deSkill=300 if prof == 333 else None)
        for v in ns.Planner.Profits(c, prof).values():
            assert v.perCraft > 0 and v.perDay > 0 and v.r.o is not None
            nprof += 1
        steps, _ = ns.Planner.Plan(c, prof, 1, 300)
        for e in ns.Panel.ShoppingList(c, steps, have, 9).values():
            assert e.qty > 0 and e.src in ("ah", "de", "vendor") and e.house in (None, 114, 117)
    # 0.4.0 options, exits and detail text on the real ladder (D-014/D-016/D-018): no errors, and timed
    import time
    t0, nopt, nmiss, npi = time.perf_counter(), 0, 0, 0
    for prof in (333, 197, 171, 164, 165, 202, 186, 185, 129):
        learned = rt.table_from({k: True for k, r in Ld.recipes.items() if r.p == prof and r.s == "auto"})
        c = ctx(rt, learned=learned, deSkill=300 if prof == 333 else None)
        steps, _ = ns.Planner.Plan(c, prof, 1, 300)
        for i in range(1, min(len(steps), 9) + 1):
            ns.Panel.StepExtra(c, prof, steps[i])
            lines, _ = ns.Panel.DetailLines(c, prof, steps[i])
            nopt += 1
            nmiss += sum(1 for t in lines.values() if ": recipe " in t)
    npi = sum(1 for r in Ld.recipes.values() if r.pi)
    dt = time.perf_counter() - t0
    print(f"generated ladder: options+detail for {nopt} steps in {dt:.2f}s; {nmiss} recipe-item lines; {npi} recipes carry pi")
    # D-021 on the real ladder: buying recipes, from 1 to 300 with known recipes only (auto) and trainer recipes off
    t0, nbuy, report = time.perf_counter(), 0, []
    for prof in (333, 197, 171, 164, 165, 202, 186, 185, 129):
        learned = rt.table_from({k: True for k, r in Ld.recipes.items() if r.p == prof and r.s == "auto"})
        c0 = ctx(rt, learned=learned, includeTrainer=False, deSkill=300 if prof == 333 else None)
        c1 = ctx(rt, learned=learned, includeTrainer=False, buyRecipes=True, deSkill=300 if prof == 333 else None)
        _, t_0 = ns.Planner.Plan(c0, prof, 1, 300)
        steps, t_1 = ns.Planner.Plan(c1, prof, 1, 300)
        assert t_1.reached >= t_0.reached
        if t_1.reached == t_0.reached:
            assert t_1.cost <= t_0.cost + 1e-6, (prof, t_0.cost, t_1.cost)   # buying never makes the same reach dearer
        nbuy += len(t_1.recipes)
        report.append(f"{Ld.professions[prof]} {t_0.reached}->{t_1.reached} ({len(t_1.recipes)} recipes)")
        for e in ns.Panel.ShoppingList(c1, steps, have, 9).values():
            assert e.qty > 0 and e.src in ("ah", "de", "vendor")
    # D-023 chain on the real ladder: never dearer than without it (same reach); print the ratio for the report
    ratios = []
    for prof in (333, 186, 164):
        dk = 300 if prof == 333 else None
        _, a = ns.Planner.Plan(ctx(rt, deSkill=dk), prof, 1, 300)
        _, b = ns.Planner.Plan(ctx(rt, deSkill=dk, chain=False), prof, 1, 300)
        if a.reached == b.reached:
            assert a.cost <= b.cost + abs(b.cost) * 0.02 + 1, (prof, a.cost, b.cost)
        ratios.append(f"{Ld.professions[prof]} {a.cost / b.cost:.2f}" if b.cost else Ld.professions[prof])
    print("generated ladder: chained / unchained route cost:", ", ".join(ratios))
    print(f"generated ladder: recipe buying in {time.perf_counter() - t0:.2f}s, {nbuy} bought: " + "; ".join(report))
    for k, r in Ld.recipes.items():
        if r.cd:
            ns.Planner.OneCraft(ctx(rt), r)  # must not raise; nil when unpriceable
            ncd += 1
    assert ncd > 0
    print(f"generated ladder: {nprof} profitable recipes across professions, {ncd} cooldown recipes")


# ---- 0.4.0: exit switches (D-017), options (D-014), exits display (D-016), missing recipes (D-018), Polestar (D-019/20)

def bs_state(g, rt, skill=15):
    g.prof.child = rt.table_from({"professionID": 164, "skillLevel": skill, "maxSkillLevel": 75})
    g.prof.base = rt.table_from({"professionID": 164, "skillLevel": skill, "maxSkillLevel": 75})
    g.recipes = rt.eval("{ [20001] = { learned = true }, [20002] = { learned = true } }")


def open_panel(g):
    for fn in list(g.loadedCallbacks.values()):
        fn()
    g.ProfessionsFrame.shown = True
    g.ProfessionsFrame.hooks.OnShow()


def test_exit_switches_change_value_route_and_profit():
    rt, ns, g = boot()
    P = ns.Planner
    off = lambda **kw: rt.table_from({k: v for k, v in kw.items()})  # noqa: E731
    # Linen Cloak: Blackwater 90 (3), Horde 50 (100), vendor 20, DE 35 (enchanters)
    assert P.Exit(ctx(rt, exits=off(ah=False)), 2569, 10) == 20                      # AH off: vendor only
    assert P.Exit(ctx(rt, exits=off(ah=False), deSkill=50), 2569, 10) == 35          # an enchanter: DE beats vendor
    assert P.Exit(ctx(rt, exits=off(ah=False, de=False), deSkill=50), 2569, 10) == 20
    assert P.Exit(ctx(rt, exits=off(ah=False, vendor=False)), 2569, 10) == 0         # nothing left: worth nothing
    assert P.Floor(ctx(rt, exits=off(vendor=False)), ns.LADDER["items"][2569])[1] == "none"
    sales, each = P.ExitPlan(ctx(rt), 2569, 10)
    assert [(x.how, x.house, x.u, x.v) for x in sales.values()] == [("ah", 117, 3, 90), ("ah", 114, 7, 50)] and each == P.Exit(ctx(rt), 2569, 10)
    # the route: Rough Grinding Stone profits only through the AH (2 x 10 - 40 = -20); AH off -> 2 x 10 - 1 = 19 > chain 12 - 5
    out, _ = steps_of(rt, ns, ctx(rt, learned=rt.table_from({20001: True, 20002: True}), includeTrainer=False), 164, 15, 25)
    assert out[0][0] == "Rough Grinding Stone", out
    out2, _ = steps_of(rt, ns, ctx(rt, learned=rt.table_from({20001: True, 20002: True}), includeTrainer=False,
                                    exits=off(ah=False)), 164, 15, 25)
    assert out2[0][0] == "Copper Chain", out2
    # profit (D-006) and a cooldown's value (D-009) follow the switches
    c = ctx(rt, learned=rt.table_from({2330: True}))
    v = P.Value(c, 2330, ns.LADDER.recipes[2330])
    assert v and v.bound
    v2 = P.Value(ctx(rt, learned=rt.table_from({2330: True}), exits=off(ah=False)), 2330, ns.LADDER.recipes[2330])
    assert v2 is None or not v2.bound
    assert P.OneCraft(ctx(rt, exits=off(ah=False)), ns.LADDER.recipes[18560])[0] == -1800  # Mooncloth: no vendor price, AH off


def test_exit_switch_commands_persist_and_show():
    # 0.4.0 saved one AH switch: it becomes both houses' (D-022), the old key goes
    rt, ns, g = boot(before="AthanorDB = { exits = { ah = false, vendor = false } }")
    db = ns.db
    assert db.exits.ah is None and db.exits.ah114 is False and db.exits.ah117 is False
    assert db.exits.de is True and db.exits.vendor is False  # missing keys filled on, saved ones kept
    rt5, ns5, g5 = boot(before="AthanorDB = { exits = { ah = true, ah117 = false } }")
    assert ns5.db.exits.ah114 is True and ns5.db.exits.ah117 is False and ns5.db.exits.ah is None  # an explicit house wins
    g.SlashCmdList.ATHANOR("exit ah on")                       # the shortcut sets both houses
    assert db.exits.ah114 is True and db.exits.ah117 is True and "Horde AH on · Blackwater AH on" in printed_last(g)
    g.SlashCmdList.ATHANOR("exit blackwater off")
    assert db.exits.ah117 is False and db.exits.ah114 is True and "Blackwater AH off" in printed_last(g)
    g.SlashCmdList.ATHANOR("exit horde off")
    assert db.exits.ah114 is False
    g.SlashCmdList.ATHANOR("exit vendor on")
    g.SlashCmdList.ATHANOR("exit bogus off")
    g.SlashCmdList.ATHANOR("exit de maybe")
    assert db.exits.de is True and "exit horde|blackwater|ah|de|vendor" in printed_last(g)  # usage, nothing changed
    g.SlashCmdList.ATHANOR("exit")
    assert "Horde AH off" in printed_last(g)
    opts = {o.label: o for o in list(g.REG.values())[0].spec.options.values()}
    assert opts["Sell at the Horde AH"].get() is False and opts["Sell at the Blackwater AH"].get() is False
    opts["Sell at the Horde AH"].set(True)
    assert db.exits.ah114 is True and db.exits.ah117 is False
    opts["Sell at the Horde AH"].set(False)
    opts["Disenchant products"].set(False)
    opts["Sell products to vendors"].set(False)
    assert db.exits.de is False and "products are worth nothing" in printed_last(g)
    opts["Sell products to vendors"].set(True)
    assert db.exits.vendor is True
    assert ns.Context(None).exits.ah114 is False  # the planner context carries them
    # the recipe-buying switch (D-021)
    assert db.buyRecipes is True and ns.Context(None).buyRecipes is True
    g.SlashCmdList.ATHANOR("recipes off")
    assert db.buyRecipes is False and ns.Context(None).buyRecipes is False and "without buying recipes" in printed_last(g)
    assert opts["Plan with recipes to buy"].get() is False
    opts["Plan with recipes to buy"].set(True)
    assert db.buyRecipes is True
    g.SlashCmdList.ATHANOR("recipes maybe")
    assert db.buyRecipes is True
    bs_state(g, rt)
    open_panel(g)
    assert "exits: vendor" in ns.Panel.frame.h3.text, ns.Panel.frame.h3.text
    g.SlashCmdList.ATHANOR("exit horde on")
    assert "exits: Horde, vendor" in ns.Panel.frame.h3.text, ns.Panel.frame.h3.text
    g.SlashCmdList.ATHANOR("exit ah on")
    g.SlashCmdList.ATHANOR("exit de on")
    assert "exits:" not in ns.Panel.frame.h3.text


def test_missing_and_recipe_item():
    rt, ns, g = boot()
    P, Ld = ns.Planner, ns.LADDER
    c = ctx(rt)
    assert P.Missing(c, 20001, Ld.recipes[20001]) is None                              # auto
    assert P.Missing(ctx(rt, learned=rt.table_from({20004: True})), 20004, Ld.recipes[20004]) is None
    m = P.Missing(c, 20003, Ld.recipes[20003])
    assert (m.kind, m.learn, m.exact, m.item) == ("item", 10, True, 30005)
    m = P.Missing(c, 20004, Ld.recipes[20004])
    assert (m.kind, m.learn, m.exact) == ("trainer", 5, False)                        # estimated (D-003)
    m = P.Missing(ctx(rt, trainer=rt.table_from({20004: rt.table_from({"skill": 20, "cost": 500})})), 20004, Ld.recipes[20004])
    assert (m.kind, m.learn, m.exact, m.cost) == ("trainer", 20, True, 500)
    m = P.Missing(ctx(rt, trainerSeen=rt.table_from({164: 50})), 20004, Ld.recipes[20004])
    assert m.kind == "other"                                                          # a trainer up to 50 didn't list it
    assert P.Missing(ctx(rt, deSkill=1), 13262, Ld.recipes[13262]) is None
    ri = P.RecipeItem(c, Ld.recipes[20003])
    assert ri.item == 30005 and ri.name == "Plans: Heavy Grinding Stone"
    assert [(h.house, h.unit, h.listed) for h in ri.houses.values()] == [(114, 12000, 2), (117, 9000, 1)]
    ri = P.RecipeItem(ctx(rt, houses=rt.table(114), vendor=rt.table_from({30005: 4000})), Ld.recipes[20003])
    assert len(ri.houses) == 1 and ri.vendor == 4000
    assert P.RecipeItem(c, Ld.recipes[20001]) is None                                  # no recipe item: nil
    ri = P.RecipeItem(c, Ld.recipes[20005])
    assert ri.item == 30008 and len(ri.houses) == 0                                   # unlisted: name only


def test_options_per_step():
    rt, ns, g = boot()
    P = ns.Planner
    c = ctx(rt, learned=rt.table_from({20001: True, 20002: True}))
    steps, _ = P.Plan(c, 164, 15, 25)
    st = steps[1]
    assert st.r.n == "Rough Grinding Stone" and st.to == 25  # the item recipe (Heavy) is never planned (D-018)
    opts = list(P.Options(c, 164, st).values())
    names = [(o.r.n, o.how, o.planned) for o in opts]
    # Heavy Grinding Stone (missing, cheapest: 10 - 50 = -40 per craft), the planned stone, then Copper Chain (12 - 5)
    assert names == [("Heavy Grinding Stone", "missing", False), ("Rough Grinding Stone", "known", True),
                     ("Copper Chain", "known", False)], names
    assert opts[1].perPt == st.cost / 10 and opts[0].missing.kind == "item" and opts[0].perPt < opts[1].perPt
    chain = opts[2]
    want = sum(7 / (1 if s < 15 else (25 - s) / 10) for s in range(15, 25)) / 10
    assert abs(chain.perPt - want) < 1e-6 and (chain["from"], chain.to, chain.points) == (15, 25, 10)
    # k = 1 keeps the planned recipe even when another is cheaper
    one = list(P.Options(c, 164, st, 1).values())
    assert [o.r.n for o in one] == ["Rough Grinding Stone"]
    # a band that starts below an item recipe's learn skill: covered from it on ("from N")
    st2 = rt.table_from({"spell": 20001, "r": ns.LADDER.recipes[20001], "from": 5, "to": 20, "crafts": 15, "cost": 150, "how": "known"})
    heavy = [o for o in P.Options(c, 164, st2, 5).values() if o.spell == 20003][0]
    assert heavy["from"] == 10 and heavy.to == 20 and heavy.points == 10


def test_route_rows_detail_and_source_text():
    rt, ns, g = boot()
    bs_state(g, rt)
    g.C_TradeSkillUI.GetRecipeSourceText = rt.eval("""function(id)
      if id == 20003 then return "Vendor: Smith|nZone: Town" end
      if id == 20004 then return SECRET_S end
      error("not this profession") end""")
    open_panel(g)
    f = ns.Panel.frame
    row = f.steps[1]
    assert "Rough Grinding Stone" in row.a.text and "/pt" in row.a.text and row.a.text.index("/pt") < row.a.text.index("Rough")
    assert "+" in row.a.text  # the stone earns: green "+…/pt" (D-015)
    assert "sells: Horde" in row.c.text and "or: Heavy Grinding Stone" in row.c.text and "(recipe)" in row.c.text, row.c.text
    assert "avg" in f.h2.text, f.h2.text
    assert "? on a step" in f.detail[1].text and not f.guide.shown
    row.more.scripts.OnClick()
    assert ns.Panel.selected == 1
    lines = [f.detail[i].text for i in range(1, 12)]
    text = "\n".join(lines)
    assert lines[0].startswith("Step 15→25 · Rough Grinding Stone"), lines
    assert "exits of Rough Grinding Stone: Horde 40c (≤500) · disenchant: no · vendor 1c" in text, text
    assert "Plan sells 30: Horde 30 → ~40c each" in text, text  # 29.3 expected crafts at yellow → 30
    assert "Options for 15→25 (cost per point):" in text and "(planned)" in text
    assert "Heavy Grinding Stone: recipe Plans: Heavy Grinding Stone · Horde 1g 20s (2 listed) · Blackwater 90s (1 listed)" in text, text
    assert "from: Vendor: Smith · Zone: Town" in text
    assert "Polestar:" not in text and not f.guide.shown        # no Polestar: no line, no button
    assert not f.star.shown
    row.more.scripts.OnClick()
    assert ns.Panel.selected is None and "? on a step" in f.detail[1].text
    # the secret / erroring source text reads as nothing (P-017); a trainer recipe's line names the trainer
    assert ns.Scan.SourceText(20004) is None and ns.Scan.SourceText(20001) is None
    o = rt.table_from({"spell": 20004, "r": ns.LADDER.recipes[20004], "how": "missing",
                       "missing": ns.Planner.Missing(ns.Context(ns.Scan.State()), 20004, ns.LADDER.recipes[20004])})
    lines2 = list(ns.Panel.SourceLines(ns.Context(ns.Scan.State()), o)[0].values())
    assert lines2 == ["Bronze Thing: learn at trainer: ~5 (estimated)"], lines2
    # a ladder from before pipeline D-029 (no pi): the recipe is named, nothing is priced as "none"
    ns.LADDER.recipes[20003].pi = None
    o3 = rt.table_from({"spell": 20003, "r": ns.LADDER.recipes[20003], "how": "missing",
                        "missing": ns.Planner.Missing(ns.Context(ns.Scan.State()), 20003, ns.LADDER.recipes[20003])})
    lines3, item3 = ns.Panel.SourceLines(ns.Context(ns.Scan.State()), o3)
    assert list(lines3.values()) == ["Heavy Grinding Stone: taught by a recipe item", "   from: Vendor: Smith · Zone: Town"] and item3 is None
    # an enchanter's exit line and a switched-off vendor
    ns.db.exits.vendor = False
    t = ns.Panel.ExitsText(ctx(rt, deSkill=50, exits=ns.db.exits), 30006)
    assert t == "exits of Heavy Grinding Stone: disenchant 70c · vendor 50c (off)", t
    t = ns.Panel.ExitsText(ctx(rt), 30006)
    assert "disenchant 70c (enchanters)" in t, t
    # the shopping list (D-010) is still written, unchanged in shape
    assert ns.db.shopping.prof == 164 and all(set(e.keys()) <= {"id", "qty", "house", "src", "via"} for e in ns.db.shopping["items"].values())


POLESTAR = r"""
psCalls = {}
psPlanners = {}
psMode = "ok"   -- "ok" | "error" | "drop"
local function log(...) psCalls[#psCalls + 1] = table.concat({ ... }, " ") end
C_Map = { GetMapInfo = function(m) if m == 1429 then return { name = "Elwynn Forest" } end if m == 1436 then return { name = "Westfall" } end end }
Polestar = {
  API = { version = PSVERSION or 1,
          ReplaceSteps = function(id, steps) log("replace", id, #steps) if psReplace then return psReplace(id, steps) end return true end },
  Lookup = {
    RegisterPlanner = function(kind, build) log("planner", kind) psPlanners[kind] = build end,
    BuildGuide = function(kind, id)
      log("build", kind, tostring(id))
      if psMode == "error" then error("boom") end
      if psPlanners[kind] then
        local g, why = psPlanners[kind](id)
        if not g then return nil, why end
        g.id = "lookup/" .. kind .. "/" .. tostring(id)
        return g
      end
      if kind ~= "recipe" or id ~= 30005 then return nil, "unknown" end
      if psMode == "drop" then
        return { id = "lookup/recipe/30005", steps = {
          { title = "NPC-B", note = "Drop chance 12%", goals = { { t = "kill", target = "NPC-B", npc = 7, map = 1436 },
                                                          { t = "collect", item = 30005, itemName = "Plans" } } } } }
      end
      return { id = "lookup/recipe/30005", title = "Plans", steps = {
        { title = "Walk", goals = { { t = "goto", map = 1429, x = 1, y = 2 } } },
        { title = "NPC-A", goals = { { t = "goto", map = 1429, x = 3, y = 4 },
                                           { t = "buy", item = 30005, itemName = "Plans", npc = 9, npcName = "NPC-A", map = 1429 } } } } }
    end,
  },
  RegisterGuide = function(g) log("register", g.id) if psRegister then return psRegister(g) end return true end,
  Engine = { SetGuide = function(id) log("set", id) return true end },
}
"""


def ps_calls(g):
    return list(g.psCalls.values())


def test_polestar_absent_and_version_mismatch():
    for before in (None, "PSVERSION = 2\n" + POLESTAR):
        rt, ns, g = boot(before=before)
        S = ns.Star
        assert not S.Available() and S.SourceOf(30005) is None
        ok, why = S.GuideMe(30005)
        assert ok is False and why == "absent" and "isn't loaded" in printed_last(g)
        S.ShowRoute()
        assert "isn't loaded" in printed_last(g)
        if before:
            assert ps_calls(g) == []                     # a version-2 API is never called
        labels = [o.label for o in list(g.REG.values())[0].spec.options.values()]
        assert "Route in Polestar" not in labels


def test_polestar_present_guide_me_source_and_route():
    rt, ns, g = boot(before=POLESTAR)
    S = ns.Star
    assert S.Available() and ps_calls(g) == ["planner athanor"]   # registered at load (D-020)
    labels = [o.label for o in list(g.REG.values())[0].spec.options.values()]
    assert labels[-1] == "Route in Polestar"
    assert S.SourceOf(30005) == "vendor NPC-A (Elwynn Forest)"
    n = len(ps_calls(g))
    assert S.SourceOf(30005) == "vendor NPC-A (Elwynn Forest)" and len(ps_calls(g)) == n   # cached per session
    assert S.SourceOf(424242) is None                                                              # Polestar: unknown
    ok = S.GuideMe(30005)
    assert ok is True and ps_calls(g)[-2:] == ["register lookup/recipe/30005", "set lookup/recipe/30005"], ps_calls(g)
    assert "guiding you to Plans: Heavy Grinding Stone" in printed_last(g)
    assert S.GuideMe(424242)[0] is False and "no guide" in printed_last(g) and "(unknown)" in printed_last(g)
    # the detail pane names Polestar's source and shows Guide me; the click opens the guide
    bs_state(g, rt)
    open_panel(g)
    f = ns.Panel.frame
    assert f.star.shown
    f.steps[1].more.scripts.OnClick()
    text = "\n".join(f.detail[i].text for i in range(1, 12))
    assert "Polestar: vendor NPC-A (Elwynn Forest)" in text, text
    assert f.guide.shown and ns.Panel.guideItem == 30005
    f.guide.scripts.OnClick()
    assert ps_calls(g)[-1] == "set lookup/recipe/30005"
    # the route as a guide: build from the remembered state, register, open; then ReplaceSteps only when it changes
    f.star.scripts.OnClick()
    assert ps_calls(g)[-3:] == ["build athanor 164", "register lookup/athanor/164", "set lookup/athanor/164"], ps_calls(g)
    assert S.routeId == "lookup/athanor/164" and "route is open" in printed_last(g)
    guide, why = g.psPlanners.athanor(164)
    assert why is None
    st1 = guide.steps[1]
    goals = [(x.t, x.spell, x.item, x.count, x.untilSkill, x.optional) for x in st1.goals.values()]
    assert goals[0] == ("buy", None, 30002, 60, None, True) and goals[-1] == ("craft", 20001, 30001, 30, 25, None), goals
    assert guide.title == "Athanor: Blacksmithing" and "per skill point" in st1.note
    assert g.psPlanners.athanor(333) == (None, "open your profession window")   # no route of that profession yet
    n = len(ps_calls(g))
    ns.Panel.Refresh()
    assert len(ps_calls(g)) == n                                  # same route: nothing sent
    g.bags = rt.table_from({30002: 100})  # all 60 stones in the bags
    bagframe = [fr for fr in g.frames.values() if fr.ev["BAG_UPDATE_DELAYED"]][0]
    bagframe.scripts.OnEvent(None, "BAG_UPDATE_DELAYED")
    assert ps_calls(g)[-1] == "replace lookup/athanor/164 1", ps_calls(g)   # the buy goal went: new steps sent
    rt.execute('psReplace = function() return false, "unknown guide" end')
    g.bags = rt.table()
    bagframe.scripts.OnEvent(None, "BAG_UPDATE_DELAYED")
    assert S.routeId is None                                       # the player closed it: forgotten
    n = len(ps_calls(g))
    bagframe.scripts.OnEvent(None, "BAG_UPDATE_DELAYED")
    assert len(ps_calls(g)) == n
    # the drop shape
    rt2, ns2, g2 = boot(before=POLESTAR + '\npsMode = "drop"')
    assert ns2.Star.SourceOf(30005) == "drop NPC-B (Westfall) · Drop chance 12%"


def test_polestar_errors_are_contained():
    rt, ns, g = boot(before=POLESTAR + '\npsMode = "error"\npsRegister = function() return false, "no steps" end')
    S = ns.Star
    assert S.SourceOf(30005) is None
    assert S.GuideMe(30005)[0] is False and "(error)" in printed_last(g)
    rt.execute('psMode = "ok"')
    assert S.SourceOf(30005) is None                                # a failed build is cached as nothing this session
    ok, why = S.GuideMe(30005)
    assert ok is False and why == "no steps" and "refused" in printed_last(g)
    # our planner never raises into Polestar, even when the panel is gone
    build = g.psPlanners.athanor
    saved = ns.Panel
    ns.Panel = rt.eval("setmetatable({}, { __index = function() error('gone') end })")
    assert build(164)[0] is None
    ns.Panel = saved
    # an API table that raises on access reads as absent
    rt3, ns3, g3 = boot(before="Polestar = setmetatable({}, { __index = function() error('nope') end })")
    assert not ns3.Star.Available() and ns3.Star.SourceOf(30005) is None
    # RegisterPlanner raising: Init fails quietly, ShowRoute says so
    rt4, ns4, g4 = boot(before=POLESTAR + "\nPolestar.Lookup.RegisterPlanner = function() error('x') end")
    assert ns4.Star.Init() is False
    ns4.Star.ShowRoute()
    assert "refused Athanor's route planner" in printed_last(g4)


# ---- 0.5.0: recipes the route buys (D-021), per-house selling switches (D-022), switch-aware disenchanting (D-023)

def lw(rt, **kw):
    base = {"buyRecipes": True, "includeTrainer": False}
    base.update(kw)
    return ctx(rt, **base)


def test_recipe_bought_when_it_pays_and_amortised():
    rt, ns, g = boot()
    P = ns.Planner
    # 1-20: the kit is 100c a point everywhere (orange); Cured Hide (learn 5) is 20c: 15 points x 80c = 1200c saved > 300c
    steps, totals = P.Plan(lw(rt), 165, 1, 20)
    got = [(st.r.n, st["from"], st.to, st.how) for st in steps.values()]
    assert got == [("Light Armor Kit", 1, 5, "known"), ("Cured Hide", 5, 20, "buy")], got
    st = steps[2]
    rc = st.recipe
    assert (rc.item, rc.price, rc.src, rc.house) == (31010, 300, "ah", 117)  # cheapest buy house (Blackwater 3s)
    assert st.recipeShare == 300 and st.recipeWins == 15 and abs(st.cost - (15 * 20 + 300)) < 1e-9  # 40c a point
    assert abs(totals.cost - (4 * 100 + 15 * 20 + 300)) < 1e-9 and len(totals.recipes) == 1
    # the price is spread over the points it wins: two steps of the same recipe share it by their points
    # (one buy, one shopping entry); here the 15 points are one step, so all 300c land on it
    # its learn skill gates it (5), and it isn't worth it for 1-8: 3 points x 80c = 240c < 300c
    steps2, _ = P.Plan(lw(rt), 165, 1, 8)
    assert [st.r.n for st in steps2.values()] == ["Light Armor Kit"]
    steps3, _ = P.Plan(lw(rt), 165, 1, 9)  # 4 points x 80c = 320c > 300c: bought, the whole price on its 4 points
    assert steps3[2].recipe and abs(steps3[2].cost - (4 * 20 + 300)) < 1e-9
    # switched off, or learned already: no purchase
    assert [st.r.n for st in P.Plan(lw(rt, buyRecipes=False), 165, 1, 20)[0].values()] == ["Light Armor Kit"]
    known, _ = P.Plan(lw(rt, learned=rt.table_from({21002: True})), 165, 1, 20)
    assert len(known) == 1 and known[1].r.n == "Cured Hide" and known[1].how == "known" and known[1].recipe is None
    assert known[1].recipeShare is None
    # /athanor house horde: the Horde price (500c) still pays; a vendor seen selling it wins; owned is free
    rc = P.Plan(lw(rt, houses=rt.table(114)), 165, 1, 20)[0][2].recipe
    assert (rc.price, rc.src, rc.house) == (500, "ah", 114)
    rc = P.Plan(lw(rt, vendor=rt.table_from({31010: 50})), 165, 1, 20)[0][2].recipe
    assert (rc.price, rc.src, rc.house) == (50, "vendor", None)
    owned = P.Plan(lw(rt, haveItem=rt.eval("function(id) if id == 31010 then return 1 end return 0 end")), 165, 1, 20)[0]
    assert owned[2].recipe.src == "bags" and owned[2].recipe.price == 0
    # its learn skill gates it, then: nobody lists it and no vendor seen: not buyable
    ns.LADDER["items"][31010] = rt.eval("{ n = 'Pattern: Cured Hide' }")
    assert [st.r.n for st in P.Plan(lw(rt), 165, 1, 20)[0].values()] == ["Light Armor Kit"]


def test_recipe_bought_to_carry_the_route_past_a_hole():
    rt, ns, g = boot()
    P = ns.Planner
    # 40-60: the kit greys at 50 and nothing else covers 50-59; Heavy Kit (learn 45, 2 leather) does, at 10s
    base, t0 = P.Plan(lw(rt, buyRecipes=False), 165, 40, 60)
    assert t0.reached == 50
    steps, t1 = P.Plan(lw(rt), 165, 40, 60)
    assert t1.reached == 60 and any(st.r.n == "Heavy Kit" and st.recipe and st.recipe.price == 1000 for st in steps.values())


def test_recipe_purchase_line_shopping_list_and_wuwei():
    rt, ns, g = boot()
    g.prof.child = rt.table_from({"professionID": 165, "skillLevel": 1, "maxSkillLevel": 20})
    g.prof.base = rt.table_from({"professionID": 165, "skillLevel": 1, "maxSkillLevel": 20})
    ns.db.includeTrainer = False
    open_panel(g)
    f = ns.Panel.frame
    row = f.steps[2]
    assert "Cured Hide" in row.a.text and "buy the recipe" in row.a.text and "40c/pt" in row.a.text, row.a.text
    assert "buy Pattern: Cured Hide 3s (Blackwater)" in row.b.text, row.b.text
    assert row.button.shown is False  # not learned yet: no Open
    row.more.scripts.OnClick()
    text = "\n".join(f.detail[i].text for i in range(1, 12))
    assert "Recipe Pattern: Cured Hide: 3s once, over the 15 points it wins" in text, text
    items = [(e.id, e.qty, e.house, e.src, e.recipe) for e in ns.db.shopping["items"].values()]
    assert (31010, 1, 117, "ah", True) in items, items
    shop_src = ROOT.parent / "Wuwei" / "Shop.lua"
    if shop_src.exists():  # Wuwei's reader (unchanged) keeps it as an AH buy at Blackwater
        wns = rt.eval("{ L = setmetatable({}, { __index = function(_, k) return k end }), Plan = { Colorize = function(a, b) return b end } }")
        rt.execute("return loadstring(...)", shop_src.read_text(encoding="utf-8"), "@Shop.lua")("Wuwei", wns)
        lst = wns.Shop.Read(ns.db)
        assert any(e.id == 31010 and e.src == "ah" and e.house == 117 and e.qty == 1 for e in lst["items"].values())
        res = wns.Shop.Build(lst, 117)
        assert any(r.id == 31010 for r in res.rows.values())
    # Polestar's route guide buys the pattern and learns it before the craft
    guide_steps = list(ns.Star.RouteSteps(ns.Context(ns.Scan.State()), ns.Panel.Compute(ns.Scan.State())[1]).values())
    goals = [(x.t, x.item, x.spell) for x in guide_steps[1].goals.values()]
    assert goals[0] == ("buy", 31010, None) and ("learn", None, 21002) in goals and goals[-1][0] == "craft", goals


def test_per_house_selling_switches_route_and_profit():
    rt, ns, g = boot()
    P = ns.Planner
    off = lambda **kw: rt.table_from(kw)  # noqa: E731
    learned = lambda: rt.table_from({20001: True, 20002: True})  # noqa: E731
    # Rough Grinding Stone sells only at Horde: switching Blackwater off changes nothing, Horde off flips the route
    out, _ = steps_of(rt, ns, ctx(rt, learned=learned(), includeTrainer=False, exits=off(ah117=False)), 164, 15, 25)
    assert out[0][0] == "Rough Grinding Stone"
    out, _ = steps_of(rt, ns, ctx(rt, learned=learned(), includeTrainer=False, exits=off(ah114=False)), 164, 15, 25)
    assert out[0][0] == "Copper Chain"
    # selling no longer follows the buy houses (D-022): buying at Blackwater only still sells the stone at Horde
    assert P.Exit(ctx(rt, houses=rt.table(117)), 30001, 1) == 40
    # profit: Minor Healing Potion sells at both houses; each switch removes its house from the sales
    c = lambda **kw: ctx(rt, learned=rt.table_from({2330: True}), **kw)  # noqa: E731
    houses = lambda v: {x.house for x in v.sales.values() if x.house}  # noqa: E731
    assert houses(P.Value(c(), 2330, ns.LADDER.recipes[2330])) == {114, 117}
    v = P.Value(c(exits=off(ah114=False)), 2330, ns.LADDER.recipes[2330])
    assert v is None or houses(v) <= {117}
    v = P.Value(c(exits=off(ah117=False)), 2330, ns.LADDER.recipes[2330])
    assert v is None or houses(v) <= {114}
    opts = list(P.ExitOptions(ctx(rt, exits=off(ah117=False)), 2569)[0].values())
    assert [(e.how, e.house, e.on) for e in opts if e.how == "ah"] == [("ah", 114, True), ("ah", 117, False)]


def test_disenchanting_values_materials_through_the_switches():
    rt, ns, g = boot()
    P, Ld = ns.Planner, ns.LADDER
    # without dg (an older ladder): the pipeline's net rows, as before
    assert P.CraftCost(ctx(rt, deSkill=1), 13262, Ld.recipes[13262], 3) == 500
    # D-023 data: gross fodder rows, the fodder's yield (2 dust per disenchant), dust's own exits
    Ld.dg = rt.eval("{ [114] = { 3, 900, 900, 1 } }")
    Ld["items"][900] = rt.eval("{ n = 'Fodder Bracers', y = { 10940, 200 } }")
    dust = Ld["items"][10940]
    dust.a114, dust.c114, dust.vs = 300, 50, 5
    c = lambda **kw: ctx(rt, deSkill=1, **kw)  # noqa: E731
    assert P.CraftCost(c(), 13262, Ld.recipes[13262], 1) == 900 - 2 * 300            # dust sells at Horde
    assert P.CraftCost(c(exits=rt.table_from({"ah114": False})), 13262, Ld.recipes[13262], 1) == 900 - 2 * 5  # only vendor
    assert P.CraftCost(c(exits=rt.table_from({"ah114": False, "vendor": False})), 13262, Ld.recipes[13262], 1) == 900
    lad, first, _rows = P.DisenchantLadder(c(), 114, 1)
    assert list(lad.values()) == [3, 300] and first == 900
    # a disenchanted product follows the same switches: Linen Cloak yields half a dust
    Ld["items"][2569].y = rt.table(10940, 50)
    assert P.Exit(c(), 2569, 10) == 150                     # DE at 0.5 x 300 beats every AH exit
    assert P.Exit(c(exits=rt.table_from({"ah114": False})), 2569, 10) == (3 * 90 + 7 * 20) / 10  # dust only vendors: 2.5c
    de = [e for e in P.ExitOptions(c(), 2569)[0].values() if e.how == "de"][0]
    assert de.v == 150
    # a yield naming a material the ladder lacks: back to the pipeline's d<h>
    Ld["items"][2569].y = rt.table(424242, 100)
    assert P.Exit(c(exits=rt.table_from({"ah114": False, "ah117": False, "vendor": False})), 2569, 1) == 35


CHAIN_LADDER = """{
  generated = "g", build = "b", houses = { 114 }, demandDays = 3, prices = { [114] = "g" },
  professions = { [333] = "Enchanting", [186] = "Mining" },
  de = { [114] = { 100, -100, 50002, 1 } },
  dg = { [114] = { 100, 300, 50002, 1 } },
  recipes = {
    [13262] = { p = 333, n = "Disenchant", y = 10, g = 10, gr = 10, s = "auto", l = 1 },
    [50010] = { p = 333, n = "Enchant Dust Thing", y = 40, g = 40, gr = 41, s = "auto", l = 1, r = { 50001, 1 } },
    [50020] = { p = 186, n = "Smelt Bar", y = 30, g = 30, gr = 31, s = "auto", l = 1, o = 50021, q = 1, r = { 50022, 1 } },
    [50030] = { p = 186, n = "Forge Thing", y = 30, g = 30, gr = 31, s = "auto", l = 1, r = { 50021, 1 } },
  },
  items = {
    [50001] = { n = "Dust", [114] = { 1000, 200 }, a114 = 120, c114 = 1000 },
    [50002] = { n = "Fodder", [114] = { 100, 300 }, y = { 50001, 200 } },
    [50021] = { n = "Bar", [114] = { 1000, 50 }, a114 = 30, c114 = 1000 },
    [50022] = { n = "Ore", [114] = { 1000, 10 } },
  },
}"""


def test_chained_disenchant_materials_the_route_uses():
    # D-023 (chain): dust the route's later enchants use counts at the purchase it avoids, the surplus at its exits
    rt, ns, g = boot()
    ns.LADDER = rt.eval(CHAIN_LADDER)
    P = ns.Planner
    c = lambda **kw: ctx(rt, houses=rt.table(114), deSkill=1, **kw)  # noqa: E731
    # 1-10 Disenchant (9 casts, 18 dust), 10-40 the enchant needs 30 dust: all 18 used, credited at 200 (not 120)
    steps, t = P.Plan(c(), 333, 1, 40)
    got = [(st.r.n, st["from"], st.to) for st in steps.values()]
    assert got == [("Disenchant", 1, 10), ("Enchant Dust Thing", 10, 40)], got
    assert abs(steps[1].cost - 9 * (300 - 2 * 200)) < 1e-6 and abs(steps[2].cost - 30 * 200) < 1e-6
    assert steps[1].chained[50001] == 200
    _, t0 = P.Plan(c(chain=False), 333, 1, 40)                       # without the chain: dust at its exit
    assert abs(t0.cost - (9 * (300 - 2 * 120) + 30 * 200)) < 1e-6 and t.cost < t0.cost
    # 1-15: only 5 used, 13 surplus at the exit (120): (5 x 200 + 13 x 120) / 18 per dust
    steps, t = P.Plan(c(), 333, 1, 15)
    each = (5 * 200 + 13 * 120) / 18
    assert abs(steps[1].chained[50001] - each) < 1e-9 and abs(steps[1].cost - 9 * (300 - 2 * each)) < 1e-6
    # every exit off: the used dust still counts (using it isn't an exit), the surplus counts for nothing
    off = rt.table_from({"ah114": False, "ah117": False, "de": False, "vendor": False})
    steps, t = P.Plan(c(exits=off), 333, 1, 15)
    assert [st.r.n for st in steps.values()] == ["Disenchant", "Enchant Dust Thing"]
    assert abs(steps[1].chained[50001] - 5 * 200 / 18) < 1e-9
    _, t0 = P.Plan(c(exits=off, chain=False), 333, 1, 15)             # unchained, DE is worthless: all enchants
    assert abs(t0.cost - 14 * 200) < 1e-6 and abs(t.cost - (9 * (300 - 2 * 5 * 200 / 18) + 5 * 200)) < 1e-6
    # the detail pane says so
    text = "\n".join(ns.Panel.DetailLines(c(), 333, P.Plan(c(), 333, 1, 15)[0][1])[0].values())
    assert "Later steps use what this makes" in text and "Dust" in text, text


def test_chain_never_credits_a_unit_twice_and_covers_crafted_reagents():
    rt, ns, g = boot()
    ns.LADDER = rt.eval(CHAIN_LADDER)
    P, Ld = ns.Planner, ns.LADDER
    c = ctx(rt, houses=rt.table(114), deSkill=1)
    # Disenchant 1-4, enchant 5-6, Disenchant 7-9, enchant 10-14: the second DE step covers the 5 after it, the first
    # only the 2 between (not those 5 again): 7 of 14 dust used
    plan = {}
    for s in range(1, 15):
        plan[s] = rt.table_from({"spell": 13262 if s <= 4 or 7 <= s <= 9 else 50010, "p": 1})
    val = P.Chain(c, Ld, rt.table(13262, 50010), rt.table_from(plan), 1, 15, rt.table())
    assert abs(val[13262][50001] - (7 * 200 + 7 * 120) / 14) < 1e-9
    # when selling nets more than buying costs, a used unit counts at the exit (you'd sell yours, buy the route's)
    Ld["items"][50001].a114 = 250
    assert abs(P.Chain(c, Ld, rt.table(13262, 50010), rt.table_from(plan), 1, 15, rt.table())[13262][50001] - 250) < 1e-9
    Ld["items"][50001].a114 = 120
    # a producer whose need comes before it gets nothing
    plan = {s: rt.table_from({"spell": 50010 if s <= 5 else 13262, "p": 1}) for s in range(1, 10)}
    assert P.Chain(c, Ld, rt.table(13262, 50010), rt.table_from(plan), 1, 10, rt.table())[13262] is None
    # crafted reagents chain too (bars for a later forge): 4 bars made, 5 needed: all at the buy price (50 > exit 30)
    plan = {s: rt.table_from({"spell": 50020 if s <= 4 else 50030, "p": 1}) for s in range(1, 10)}
    assert P.Chain(c, Ld, rt.table(50020, 50030), rt.table_from(plan), 1, 10, rt.table())[50020][50021] == 50
    # an unpicked producer is credited against the demand nothing picked covers, at its first-guess crafts (10 bars,
    # 9 needed): (9 x 50 + 1 x 30) / 10
    plan = {s: rt.table_from({"spell": 50030, "p": 1}) for s in range(1, 10)}
    assert abs(P.Chain(c, Ld, rt.table(50020, 50030), rt.table_from(plan), 1, 10, rt.table())[50020][50021] - 48) < 1e-9
    # and the route picks the smelt before the forge once the bars count at the buy they save
    ns.LADDER.recipes[50020].gr = 5
    ns.LADDER.recipes[50020].y = 5
    steps, _ = P.Plan(c, 186, 1, 20)
    assert [st.r.n for st in steps.values()] == ["Smelt Bar", "Forge Thing"]


def main():
    test_chance_colour_and_learn_estimate()
    test_ladder_cost_and_filter4()
    test_unit_price_vendor_first_then_cheapest_house_and_fodder()
    test_craft_cost_exit_and_disenchant()
    test_plan_route_switches_and_gates()
    test_plan_trainer_learn_level_and_known()
    test_plan_disenchant_and_stop()
    test_profit_counts_once_and_prefers_fewer_crafts()
    test_shopping_uses_bags_once()
    test_trainer_and_merchant_scans()
    test_craft_log_and_secret_guard()
    test_state_and_panel()
    test_exit_demand_cap_and_trainer_seen()
    test_fills_split_the_book_and_short_goes_to_the_dearest()
    test_profit_value_best_quantity_houses_floor_and_cooldown()
    test_profits_rank_known_recipes_only()
    test_profit_rows_label_clamp_and_every_house()
    test_cooldown_reads_casts_and_categories()
    test_bare_ready_read_needs_trust()
    test_foreign_profession_views_write_nothing()
    test_cooldown_rows_one_per_category_and_print_all()
    test_shopping_list_contract()
    test_shopping_list_end_to_end_through_wuwei_shop()
    test_panel_views_and_shopping_write()
    test_orrery_menu_runs_the_slash_paths()
    test_exit_switches_change_value_route_and_profit()
    test_exit_switch_commands_persist_and_show()
    test_missing_and_recipe_item()
    test_options_per_step()
    test_route_rows_detail_and_source_text()
    test_polestar_absent_and_version_mismatch()
    test_polestar_present_guide_me_source_and_route()
    test_polestar_errors_are_contained()
    test_recipe_bought_when_it_pays_and_amortised()
    test_recipe_bought_to_carry_the_route_past_a_hole()
    test_recipe_purchase_line_shopping_list_and_wuwei()
    test_per_house_selling_switches_route_and_profit()
    test_disenchanting_values_materials_through_the_switches()
    test_chained_disenchant_materials_the_route_uses()
    test_chain_never_credits_a_unit_twice_and_covers_crafted_reagents()
    test_generated_ladder_smoke()
    print("Athanor harness: OK")


if __name__ == "__main__":
    main()
