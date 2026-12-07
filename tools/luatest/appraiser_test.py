"""Offline harness for addons/Appraiser: runs the addon in Lua 5.1 (lupa) against mocked WoW APIs.

  uv run --no-project --with lupa python tools/luatest/appraiser_test.py
Covers:
- valuation: vendor/AH/DE exits, demand caps across houses, bound and BoP, the DE skill gate, no-vendor items, the
  1s deposit minimum of a small post (D-009);
- bag verdicts (D-005 order, the AH minimum gain, partly soulbound stacks), net worth parts sharing one cap (D-006),
  COD mail, owned auctions per house (empty first list, AH-open gate, expiry), the all-characters total;
- upgrade rules (D-004): empty slots, rings, two-handers, off-hands, dual-wield, armor types, unusable items;
- earnings (D-007): money and item deltas, the login settle, the transfer gate and its linger, equipping a bag,
  sessions across reloads and gaps;
- the reward picker: collection, best value, labels, the chat line once, choices still loading, clearing off the
  reward page, and that it never chooses for you;
- bag tags (fresh scan, keyring, soulbound slots), one scan per event burst, the window's lines, slash commands,
  the secret guards (P-017) and a static scan for forbidden calls;
- mutation checks: every safety guard is broken in memory and the suite must fail (no file is modified);
- a smoke run on the generated Data/Values.lua when present.
Synthetic numbers only (the repo is public).
"""
import re
from pathlib import Path

import lupa.lua51 as lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Appraiser"
FILES = ["Locales/enUS.lua", "Value.lua", "Polestar.lua", "House.lua", "Gear.lua", "Inventory.lua", "Session.lua", "Rewards.lua", "Tags.lua",
         "Panel.lua", "Core.lua"]

MOCK = r"""
format = string.format
printed = {}
function print(...) local t = {} for i = 1, select('#', ...) do t[#t+1] = tostring(select(i, ...)) end printed[#printed+1] = table.concat(t, " ") end
serverTime = 1795161600 -- 2026-11-20T08:00:00Z
clock = 1000
function GetServerTime() return serverTime end
function GetTime() return clock end
function date(fmt, t) return "11-20 08:00" end
-- Secrets: any use but holding, storing or issecretvalue() errors; type() reports the real type (P-017).
local function Secret(kind)
  local s = newproxy(true)
  local mt = getmetatable(s)
  local function boom() error("attempt to use a secret value", 2) end
  for _, k in ipairs({ "__index", "__newindex", "__concat", "__len", "__lt", "__le", "__call", "__unm", "__add", "__sub",
                       "__mul", "__div", "__mod", "__pow", "__tostring" }) do mt[k] = boom end
  return s, kind
end
SECRET_NUM = Secret()
SECRET_STR = Secret()
SECRET_BOOL = Secret()
local rawtype = type
function type(v)
  if rawequal(v, SECRET_NUM) then return "number" end
  if rawequal(v, SECRET_STR) then return "string" end
  if rawequal(v, SECRET_BOOL) then return "boolean" end
  return rawtype(v)
end
function issecretvalue(v) return rawequal(v, SECRET_NUM) or rawequal(v, SECRET_STR) or rawequal(v, SECRET_BOOL) end

-- Hooks: hooksecurefunc(name, fn) on a global, or hooksecurefunc(table, name, fn).
function hooksecurefunc(a, b, c)
  local t, name, fn = _G, a, b
  if rawtype(a) == "table" then t, name, fn = a, b, c end
  local orig = t[name]
  t[name] = function(...) local r = { orig(...) } fn(...) return unpack(r) end
end
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
selfLoaded = {}
EventUtil = { ContinueOnAddOnLoaded = function(name, fn)
  if name == "Appraiser" then selfLoaded[#selfLoaded+1] = fn else fn() end end }
function fireSelfLoaded() for _, fn in ipairs(selfLoaded) do fn() end selfLoaded = {} end
tickers, afters, afterRan = {}, {}, 0
C_Timer = { NewTicker = function(s, fn) tickers[#tickers+1] = fn return {} end, After = function(s, fn) afters[#afters+1] = fn end }
function runAfters() while afterRan < #afters do afterRan = afterRan + 1 afters[afterRan]() end end

-- Frames
local function Region()
  local r = { text = "", shown = true }
  function r:SetText(t) self.text = t end
  function r:GetText() return self.text end
  function r:SetShown(v) self.shown = v and true or false end
  function r:Show() self.shown = true end
  function r:Hide() self.shown = false end
  setmetatable(r, { __index = function() return function() end end })
  return r
end
eventFrames = {}
function CreateFrame(kind, name, parent, template)
  local f = { ev = {}, shown = true, scripts = {}, parent = parent, level = 1 }
  function f:RegisterEvent(e) self.ev[e] = true end
  function f:SetScript(n, fn) self.scripts[n] = fn end
  function f:Show() self.shown = true end
  function f:Hide() self.shown = false end
  function f:IsShown() return self.shown end
  function f:SetShown(v) self.shown = v and true or false end
  function f:SetFrameLevel(l) self.level = l end
  function f:GetFrameLevel() return self.level end
  function f:CreateTexture() return Region() end
  function f:CreateFontString() return Region() end
  function f:SetText(t) self.label = t end
  function f:HookScript(n, fn) local h = rawget(self, "hooks") or {} h[n] = fn rawset(self, "hooks", h) end
  setmetatable(f, { __index = function() return function() end end })
  eventFrames[#eventFrames+1] = f
  return f
end
function overlaysOf(btn)
  local out = {}
  for _, f in ipairs(eventFrames) do if rawequal(f.parent, btn) then out[#out+1] = f end end
  return out
end
function fire(event, ...)
  for _, f in ipairs(eventFrames) do
    if f.ev[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
  end
end
UIParent = CreateFrame()
SlashCmdList = {}

-- Items: [id] = { equipLoc, classID, subclassID, ilvl, sell, bind, usable, name }
itemdb = {}
local function IdOf(x)
  if rawtype(x) == "number" then return x end
  if rawtype(x) == "string" then return tonumber(x:match("item:(%d+)")) end
end
C_Item = {
  GetItemInfoInstant = function(x) local id = IdOf(x) local it = itemdb[id] or {}
    return id, "", "", it.equipLoc or "", 0, it.classID or 15, it.subclassID or 0 end,
  GetItemInfo = function(x) local id = IdOf(x) local it = itemdb[id]
    if not it then return nil end
    return it.name or "x", "item:" .. id, 2, it.ilvl or 1, 1, "", "", 1, it.equipLoc or "", 0, it.sell or 0,
      it.classID or 15, it.subclassID or 0, it.bind or 0 end,
  GetDetailedItemLevelInfo = function(x) local it = itemdb[IdOf(x)] return it and it.ilvl end,
  DoesItemExist = function(loc) return worn[loc.slot] ~= nil end,
  GetItemID = function(loc) return worn[loc.slot].id end,
  GetCurrentItemLevel = function(loc) levelCalls = levelCalls + 1 return worn[loc.slot].ilvl end,
  GetItemNameByID = function(id) return itemdb[id] and itemdb[id].name end,
}
levelCalls, canUseCalls, infoCalls = 0, 0, 0
C_PlayerInfo = { CanUseItem = function(id) canUseCalls = canUseCalls + 1 return not (itemdb[id] and itemdb[id].usable == false) end }
worn = {}  -- [slot] = { id, ilvl }
ItemLocation = { CreateFromEquipmentSlot = function(self, s) return { slot = s } end }

-- Containers: contents[bag][slot] = { itemID, stackCount, isBound, hasNoValue, quest }
contents = {}
C_Container = {
  GetContainerNumSlots = function(bag) return contents[bag] and contents[bag].size or 0 end,
  GetContainerItemInfo = function(bag, slot) infoCalls = infoCalls + 1 local c = contents[bag] and contents[bag][slot]
    if not c then return nil end
    return { itemID = c.itemID, stackCount = c.stackCount, isBound = c.isBound or false, hasNoValue = c.hasNoValue or false,
             hyperlink = c.hyperlink or ("item:" .. tostring(c.itemID)), itemName = "n" } end,
  GetContainerItemQuestInfo = function(bag, slot) local c = contents[bag] and contents[bag][slot]
    return { isQuestItem = (c and c.quest) or false, isActive = false } end,
  ContainerIDToInventoryID = function(b) return 30 + b end,
}
equippedBags = {} -- [inventoryID] = itemID
function GetInventoryItemID(unit, inv) return equippedBags[inv] end
Enum = { BankType = { Character = 0, Account = 2 }, AuctionStatus = { Active = 0, Sold = 1 } }
bankTabs = { [0] = { 6 }, [2] = { 15 } }
accountViewable = true
C_Bank = { FetchPurchasedBankTabIDs = function(t) return bankTabs[t] end, CanViewBank = function(t) return accountViewable end }
inbox, inboxTotal = {}, nil
function GetInboxNumItems() return #inbox, inboxTotal or #inbox end
function GetInboxHeaderInfo(i) local m = inbox[i] return nil, nil, "s", "subj", m.money or 0, m.cod or 0, 3, #(m.items or {}) end
function GetInboxItem(i, a) local it = inbox[i].items and inbox[i].items[a] if it then return "n", it[1], nil, it[2], 1, true, it[3] or false end end
owned = {}
depositQuote = 900 -- 100 Light Leather for 24 h: 900 at a faction house (0.6 x vendor 15 x 100), 4500 at Blackwater
C_AuctionHouse = { GetNumOwnedAuctions = function() return #owned end, GetOwnedAuctionInfo = function(i) return owned[i] end,
  CalculateCommodityDeposit = function(item, duration, qty) return depositQuote end }
function UnitFactionGroup() return "Horde", "Horde" end
function GetSubZoneText() return "" end
money = 10000
function GetMoney() return money end
playerName, playerSecond = "Oannes", "Pazuzu"
function UnitName() return playerName, playerSecond end
function GetRealmName() return "Camelot" end
function UnitClass() return "Mage", "MAGE", 8 end
function UnitLevel() return 30 end
zone = "Barrens"
function GetZoneText() return zone end
profs = {}
function GetProfessions() return profs[1], profs[2] end
function GetProfessionInfo(i) local p = profIndex[i] return p.name, 0, p.rank, 300, 0, 0, p.line, p.mod or 0 end
profIndex = {}
-- Quest reward page
choices = {}
function GetNumQuestChoices() return #choices end
function GetQuestItemInfoLootType(kind, i) return choices[i].lootType or 0 end
function GetQuestItemInfo(kind, i) local c = choices[i] return c.name, 1, c.count or 1, 2, c.usable, c.id end
function GetQuestItemLink(kind, i) return "item:" .. tostring(choices[i].id) end
function GetQuestID() return 42 end
QUEST_TEMPLATE_REWARD = { reward = true }
QUEST_TEMPLATE_DETAIL = { detail = true }
displayed = 0
function QuestInfo_Display(template) displayed = displayed + 1 end
QuestFrameRewardPanel = CreateFrame()
QuestFrameRewardPanel.shown = false
function MakeButton(kind, id, bag)
  local b = { type = kind, objectType = "item", id = id, bag = bag, shown = true, level = 5 }
  function b:GetID() return self.id end
  function b:GetBagID() return self.bag end
  function b:IsShown() return self.shown end
  function b:GetFrameLevel() return self.level end
  return b
end
QuestInfoFrame = { itemChoice = 0, rewardsFrame = { RewardButtons = {} } }
-- Bags UI
ContainerFrameCombinedBags = { shown = true, buttons = {}, painted = 0 }
function ContainerFrameCombinedBags:UpdateItems() self.painted = self.painted + 1 end
function ContainerFrameCombinedBags:IsShown() return self.shown end
function ContainerFrameCombinedBags:EnumerateValidItems() return ipairs(self.buttons) end
ContainerFrameContainer = { ContainerFrames = {} }
"""

# Synthetic exits in the Data/Values.lua contract ("v,f,k|a,c,d,s|a,c,d,s", houses 114, 117).
VALUES = r"""
local _, ns = ...
ns.VALUES = { generated = "g", build = "1.60.1.1", houses = { 114, 117 },
  snap = { [114] = "2026-11-20T05:00:00Z", [117] = "2026-11-20T02:00:00Z" },
  post = { min = 0, hours = 24, sellThrough = 0.25, rate = { [114] = 0.025, [117] = 0.125 } }, -- no minimum but in its own test
  items = {
    [100] = "10|500,5|900,2",       -- cloth: vendor 10, AH 500 (cap 5) at Horde, 900 (cap 2) at Blackwater
    [200] = "300,,25|,,800|,,700",  -- green: vendor 300, DE 800 at Horde (skill 25), 700 at Blackwater
    [201] = "300,,25|2000,1,800",   -- green with an AH exit for one unit
    [301] = "200,1|5000,3",         -- binds on pickup: an AH number must never be used
    [400] = "50,4",                 -- no-disenchant gear: vendor only
    [500] = "7",                    -- grey junk
    [600] = "100|120,10",           -- AH barely above vendor
    [700] = "|400,3",               -- no vendor price, AH only
    [800] = "40",                   -- a potion
    [900] = "500,,1|,,600",         -- armor for the upgrade tests
    [302] = "100,2|5000,3",         -- quest-bound (flag 2) with a stray AH number
    [303] = "100|5000,3",           -- an AH number, but the client says it binds on pickup
    [202] = "900,,25|,,800",        -- disenchants for less than the vendor pays
    [601] = "5|200,4",              -- cheap: one unit's post is eaten by the 1s deposit minimum
    [701] = "|30,3",                -- no vendor price and an AH exit under the minimum gain
    [802] = "40",                   -- a potion you can't use
    [7000] = "500|2000,5",          -- a bag
    [1001] = "400|280,50,,1000|,1,,1500", -- sells, but the deposits it loses at 25 % sell-through leave less than vendor
    [1002] = "1000|,5,,1300",       -- sells for a little more than vendor: the AH needs 75 % sell-through, past BE_MAX
  },
}
"""

ITEMS = r"""
itemdb[200] = { equipLoc = "INVTYPE_CHEST", classID = 4, subclassID = 1, ilvl = 20, sell = 300, name = "Green Robe" }
itemdb[201] = { equipLoc = "INVTYPE_CLOAK", classID = 4, subclassID = 1, ilvl = 18, sell = 300, name = "Cloak" }
itemdb[400] = { equipLoc = "INVTYPE_WEAPON", classID = 2, subclassID = 0, ilvl = 15, sell = 50, name = "Wand" }
itemdb[800] = { classID = 0, name = "Potion", sell = 40 }
itemdb[900] = { equipLoc = "INVTYPE_HEAD", classID = 4, subclassID = 3, ilvl = 25, sell = 500, name = "Mail Helm" }
itemdb[901] = { equipLoc = "INVTYPE_FINGER", classID = 4, subclassID = 0, ilvl = 22, name = "Ring" }
itemdb[902] = { equipLoc = "INVTYPE_2HWEAPON", classID = 2, subclassID = 1, ilvl = 30, name = "Axe" }
itemdb[903] = { equipLoc = "INVTYPE_SHIELD", classID = 4, subclassID = 6, ilvl = 40, name = "Shield" }
itemdb[904] = { equipLoc = "INVTYPE_HEAD", classID = 4, subclassID = 1, ilvl = 40, name = "Cloth Hat" }
itemdb[905] = { equipLoc = "INVTYPE_HEAD", classID = 4, subclassID = 4, ilvl = 40, name = "Plate Helm", usable = false }
itemdb[999] = { name = "Unlisted", sell = 33 }
itemdb[802] = { classID = 0, name = "Strange Potion", sell = 40, usable = false }
itemdb[906] = { equipLoc = "INVTYPE_HEAD", classID = 4, subclassID = 3, ilvl = 30, sell = 500, name = "Mail Helm 2" }
itemdb[303] = { name = "Bound Bracers", bind = 1, sell = 100 }
"""

MUTANTS = []  # filled at the bottom: (label, file, old, new)


def boot(mutant=None, with_values=True, login=True):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    rt.execute(ITEMS)
    g = rt.globals()
    ns = rt.table()
    if with_values:
        rt.execute("return loadstring(...)", VALUES, "@Values.lua")("Appraiser", ns)
    for f in FILES:
        src = (ROOT / f).read_text(encoding="utf-8")
        if mutant and mutant[1] == f:
            assert src.count(mutant[2]) == 1, f"mutant anchor not unique/found: {mutant[0]}"
            src = src.replace(mutant[2], mutant[3])
        fn = rt.execute("return loadstring(...)", src, "@" + f)
        assert fn is not None, f"{f} failed to compile" + (f" under mutant {mutant[0]}" if mutant else "")
        fn("Appraiser", ns)
    g.fireSelfLoaded()
    if login:
        g.fire("PLAYER_ENTERING_WORLD", True, False)
    return rt, ns, g


def T(rt, d):
    return rt.table_from(d)


def exit_(rt, ns, id_, q=1, **ctx):
    total, e = ns.Value.Exit(id_, q, T(rt, ctx))
    return total, e


def strip(s):
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", s or "")


# ---------------------------------------------------------------------------------------------------------------
def test_value_exits_and_caps():
    rt, ns, g = boot()
    t, e = exit_(rt, ns, 100)
    assert t == 900 and e.kind == "ah" and e.house == 117
    t, e = exit_(rt, ns, 100, 10)  # 2 at 900 (BW) + 5 at 500 (Horde) + 3 at vendor 10
    assert t == 2 * 900 + 5 * 500 + 3 * 10 and e.ahUnits == 7 and e.floorKind == "vendor"
    t, e = exit_(rt, ns, 100, 3, houses=rt.table(114))  # Horde only
    assert t == 3 * 500
    t, e = exit_(rt, ns, 999)  # not in the data file: the client's sell price
    assert t == 33 and e.kind == "vendor"
    t, e = exit_(rt, ns, 500, 1, noVendor=True)  # the client says no vendor will buy it
    assert t == 0 and e.kind == "none"
    t, e = exit_(rt, ns, 700, 4)  # AH only: 3 sell, the 4th has no floor
    assert t == 1200 and e.kind == "ah"


def test_post_deposit_minimum():
    """D-009: a post's deposit is at least 1s; the pipeline's `a` only took per-unit deposits off. With the realised
    sell-through 0.25 (synthetic), each post loses (1 - 0.25) / 0.25 = 3 deposits on average before it sells."""
    rt, ns, g = boot()
    ns.VALUES.post.min = 100
    k = 3
    t, e = exit_(rt, ns, 700)  # no vendor price: the whole 1s is extra
    assert abs(t - (400 - 100 * k)) < 1e-6 and e.kind == "ah"
    t, e = exit_(rt, ns, 601)  # 200 per unit, but the post loses 97c x 3 first: vendor is better
    assert t == 5 and e.kind == "vendor" and e.ahUnits == 0
    t, e = exit_(rt, ns, 601, 4)  # four units: 4 x 3c per-unit deposits, 88c short of the minimum
    assert abs(t - (800 - 88 * k)) < 1e-6 and e.kind == "ah" and e.ahUnits == 4
    t, e = exit_(rt, ns, 600, 10)  # 10 x 60c is above the minimum: no surcharge
    assert t == 1200
    assert ns.Value.PostSurcharge(10, 117, 4) == 0 and abs(ns.Value.PostSurcharge(10, 117, 1) - 70 * k) < 1e-6
    v = ns.Inventory.Verdict(601, T(rt, {"n": 1, "b": 0}), T(rt, {}))
    # no AH tag for one cheap unit; at 41 % sell-through the minimum would cost only 97c x 1.44 (D-010): V*
    assert v.kind == "vendor" and ns.Inventory.Tag(v) == ("V*", "ffa0a0a0") and v.be == 0.41, v.be
    ns.VALUES.post = None  # an older data file: the game's rules and the placeholder 0.5
    assert ns.Value.PostSurcharge(0, 114, 1) == 100


def test_value_disenchant_gate_and_binding():
    rt, ns, g = boot()
    t, e = exit_(rt, ns, 200)
    assert t == 300 and e.kind == "vendor" and e.deNote == 800 and e.deHouse == 114  # no Enchanting: a note only
    t, e = exit_(rt, ns, 200, 1, deSkill=24)
    assert t == 300 and e.deNote == 800  # skill below the bracket's
    t, e = exit_(rt, ns, 200, 1, deSkill=25)
    assert t == 800 and e.kind == "de" and e.house == 114 and e.deNote is None
    t, e = exit_(rt, ns, 201, 2, deSkill=30)
    assert t == 2000 + 800 and e.kind == "ah"
    t, e = exit_(rt, ns, 201, 1, deSkill=30, bound=True)  # soulbound: no AH, still disenchantable by you
    assert t == 800 and e.kind == "de"
    t, e = exit_(rt, ns, 301)  # BoP flag: the AH number is never used
    assert t == 200 and e.kind == "vendor"
    t, e = exit_(rt, ns, 202)
    assert t == 900 and e.deNote is None  # DE below vendor: not worth a note
    t, e = exit_(rt, ns, 400, 1, deSkill=300)
    assert t == 50 and e.deNote is None  # no-disenchant gear: no DE value at all


def test_verdicts():
    rt, ns, g = boot()
    V = lambda id_, ctx=None, **r: ns.Inventory.Verdict(id_, T(rt, {"n": 1, "b": 0, **r}), T(rt, ctx or {}))  # noqa: E731
    v = V(600)
    assert v.kind == "vendor" and v.value == 100  # +20c over vendor: not worth the trip
    v = V(600, n=10)
    assert v.kind == "ah" and v.value == 1200 and v.house == 114 and v.ahUnits == 10
    v = V(700)
    assert v.kind == "ah"  # no vendor price at all: the AH is the only exit
    assert V(100, quest=True).kind == "keep" and V(100, quest=True).why == "quest"
    assert V(800, consumable=True).why == "consumable"
    assert V(800, {"keep": rt.table_from({800: False})}, consumable=True).kind == "vendor"  # pinned "triage"
    assert V(100, {"keep": rt.table_from({100: True})}).why == "pinned"
    u = V(900, upgrade=3)
    assert u.kind == "keep" and u.why == "upgrade" and u.delta == 3
    assert V(200).kind == "vendor" and V(200).deNote == 800
    d = V(200, {"deSkill": 50})
    assert d.kind == "de" and d.deNote is None
    assert V(201, n=1, b=1).kind == "vendor"  # bound: no AH
    m = V(201, n=2, b=1)  # one unbound unit sells at the AH, the soulbound one goes to the vendor
    assert m.kind == "ah" and m.value == 2000 and m.n == 1 and m.bound.kind == "vendor" and m.bound.value == 300
    assert ns.Inventory.VerdictValue(m) == 2300
    assert V(500, noVendor=True).why == "novalue"
    c = V(701)  # no vendor price, and the AH gain is under the minimum: nothing worth doing
    assert c.kind == "keep" and c.why == "cheap"
    tag = lambda v: ns.Inventory.Tag(v)  # noqa: E731
    assert tag(V(100)) == ("BW", "ffff8040") and tag(V(600, n=10))[0] == "AH" and tag(d)[0] == "DE"
    assert tag(V(400))[0] == "V" and tag(V(100, quest=True))[0] == "K"


def test_sell_through_break_even():
    """D-010: per-house sell-through from the data file; the AH exit re-derived from s at a what-if sell-through; a
    non-AH verdict carries the lowest sell-through at which the AH would win (tag V*). Synthetic numbers: vendor 400,
    Horde sale net 1000, a 24 h unit deposit of 240 at Horde and 1200 at Blackwater."""
    rt, ns, g = boot()
    ns.VALUES.post.sellThrough = T(rt, {114: 0.25, 117: 0.5})
    Vl = ns.Value
    assert Vl.SellThrough(114) == 0.25 and Vl.SellThrough(117) == 0.5
    x = Vl.Decode(1001).h
    assert x[114].a == 280 and x[114].s == 1000 and x[117].a is None and x[117].c == 1 and x[117].s == 1500
    assert Vl.Decode(100).h[114].s == 500  # s omitted in the file: it equals a
    it = Vl.Facts(1001)
    assert Vl.AhAt(it, 114, 0.5) == 1000 - 240 and Vl.AhAt(it, 114, 0.1) is None  # 1000 - 240 x 9 < 1
    assert Vl.AhAt(it, 117, 0.5) == 1500 - 1200
    t, e = exit_(rt, ns, 1001)
    assert t == 400 and e.kind == "vendor"  # the file's a (280) is below vendor
    t, e = exit_(rt, ns, 1001, 1, p=T(rt, {114: 0.5}))
    assert t == 760 and e.kind == "ah" and e.house == 114
    V = lambda id_, **r: ns.Inventory.Verdict(id_, T(rt, {"n": 1, "b": 0, **r}), T(rt, {}))  # noqa: E731
    v = V(1001)
    # AH wins when 1000 - 240 (1 - p) / p - 400 >= 50: p >= 240 / 790 = 30.4 % -> 31 %. Blackwater: 1500 - 1200 (1 - p) / p
    # - 400 >= 50 needs 45.3 % -> 46 %, so Horde is the nearer house even though Blackwater's own rate is higher.
    assert v.kind == "vendor" and v.be == 0.31 and v.beHouse == 114 and v.beNow == 0.25
    assert ns.Inventory.Tag(v) == ("V*", "ffa0a0a0")
    row = strip(ns.Panel.BagRow(1001, T(rt, {"n": 1, "b": 0}), v))
    assert "vendor 4s" in row and "AH at Horde if 31%+ sell (now 25%)" in row, row
    # 1300 - 600 (1 - p) / p - 1000 >= 100 needs p >= 75 %: above BE_MAX (60 %), so no star
    assert V(1002).be is None and ns.Inventory.Tag(V(1002)) == ("V", "ffa0a0a0")
    assert V(1001, b=1).be is None  # soulbound: never an AH exit, so no break-even
    m = V(1001, n=2, b=1)
    assert m.be is not None and m.bound.be is None
    assert V(100).be is None and V(1001, quest=True).be is None  # already AH; kept for a reason
    ns.VALUES.post.sellThrough = 0.25  # an older data file: one number for every house
    assert Vl.SellThrough(117) == 0.25
    ns.VALUES.post.sellThrough = T(rt, {114: 0.5})
    assert Vl.SellThrough(117) == Vl.POST.sellThrough  # a house the file doesn't list: the placeholder


def test_net_worth_parts_share_one_cap():
    rt, ns, g = boot()
    now = g.serverTime
    rec = rt.eval("""function(now) return {
      money = 5000, mailMoney = 300,
      mailCODs = { { items = { [201] = { 1, 0 } }, cod = 100 }, { items = { [500] = { 1, 0 } }, cod = 5000 } },
      bags = { [100] = { 2, 0 } }, bank = { [100] = { 3, 0 } }, mail = { [100] = { 5, 0 } },
      auctions = { [114] = { at = now - 100, rows = { { 301, 1, now + 100 }, { 600, 1, now - 1 } } },
                   [117] = { at = now - 90000, rows = { { 600, 5, now + 100 } } } },
    } end""")(now)
    total, parts = ns.Inventory.Worth(rec, T(rt, {}), now)
    cloth = 2 * 900 + 5 * 500 + 3 * 10  # 10 units across three parts share the caps
    assert abs(parts.bags - cloth * 0.2) < 1e-6 and abs(parts.bank - cloth * 0.3) < 1e-6
    # mail: its share of the cloth, the money, a COD mail worth 2000 for 100, and one charging more than it holds (0)
    assert abs(parts.mail - (cloth * 0.5 + 300 + 1900)) < 1e-6
    # auctions: the live row only (an expired row and a snapshot older than a day count for nothing)
    assert parts.auctions == 200 and parts.money == 5000
    assert abs(total - (5000 + cloth + 300 + 1900 + 200)) < 1e-6
    counts, oldest = ns.Inventory.LiveAuctions(rec.auctions, now)
    assert counts[301][1] == 1 and counts[600] is None and oldest == now - 100
    assert ns.Inventory.LiveAuctions(rec.auctions, now + 200)[0][301] is None  # expired by its time left


def test_all_characters_valued_together():
    """D-006: the footer values every character as one holding: one demand cap per item, the best enchanter's skill."""
    rt, ns, g = boot()
    chars = rt.eval("""{
      ["A"] = { money = 100, de = 30, bags = { [100] = { 3, 0 } } },
      ["B"] = { money = 200, bags = { [100] = { 3, 0 }, [200] = { 1, 0 } } },
    }""")
    each = sum(ns.Inventory.Worth(chars[k], T(rt, {"deSkill": chars[k].de}), g.serverTime)[0] for k in ("A", "B"))
    assert each == 100 + 2300 + 200 + 2300 + 300  # each character's cloth gets both AH caps; B can't disenchant
    grand, best = ns.Inventory.Grand(chars, None, T(rt, {}), g.serverTime)
    assert best == 30 and grand == 300 + (2 * 900 + 4 * 500) + 800  # 6 cloth share the caps; A disenchants B's green
    acct = rt.eval("{ [100] = { 1, 0 } }")
    assert ns.Inventory.Grand(chars, acct, T(rt, {}), g.serverTime)[0] == grand + 500  # the 7th cloth: 5th Horde unit
    ns.db.chars = chars
    rows, footer = ns.Panel.WorthLines(ns.db, "A", g.serverTime)
    assert "valued together" in strip(footer) and ns.Value.Money(grand) in strip(footer)


def test_upgrades():
    rt, ns, g = boot()
    D = ns.Gear.Delta
    worn = {}
    wf = lambda s: worn.get(s)  # noqa: E731

    def cand(**k):
        return T(rt, {"usable": True, **k})

    def w(**k):
        return T(rt, k)
    assert D(cand(equipLoc="INVTYPE_HEAD", ilvl=10, classID=4, subclassID=1), wf) == (10, True)  # empty slot
    worn[1] = w(ilvl=12, classID=4, subclassID=3, equipLoc="INVTYPE_HEAD")
    assert D(cand(equipLoc="INVTYPE_HEAD", ilvl=20, classID=4, subclassID=1), wf) is None  # cloth on a mail wearer
    assert D(cand(equipLoc="INVTYPE_HEAD", ilvl=20, classID=4, subclassID=3), wf) == 8
    assert D(cand(equipLoc="INVTYPE_HEAD", ilvl=12, classID=4, subclassID=3), wf) is None  # equal is no upgrade
    assert D(cand(equipLoc="INVTYPE_HEAD", ilvl=30, classID=4, subclassID=4, usable=False), wf) is None
    worn[11], worn[12] = w(ilvl=20), w(ilvl=10)
    assert D(cand(equipLoc="INVTYPE_FINGER", ilvl=15), wf) == 5  # vs the lower ring
    worn[16], worn[17] = w(ilvl=20, equipLoc="INVTYPE_WEAPON"), w(ilvl=25, equipLoc="INVTYPE_SHIELD")
    assert D(cand(equipLoc="INVTYPE_2HWEAPON", ilvl=24), wf) is None  # must beat both hands
    assert D(cand(equipLoc="INVTYPE_2HWEAPON", ilvl=26), wf) == 1
    worn[17] = w(ilvl=None, equipLoc="INVTYPE_SHIELD")  # a hand we can't size up: no claim either way
    assert D(cand(equipLoc="INVTYPE_2HWEAPON", ilvl=26), wf) is None
    worn[17] = w(ilvl=10, equipLoc="INVTYPE_SHIELD")
    assert D(cand(equipLoc="INVTYPE_WEAPON", ilvl=15), wf) is None  # a weapon competes with the main hand, not a shield
    worn[17] = w(ilvl=10, equipLoc="INVTYPE_WEAPON")  # dual-wielding: against the weaker hand
    assert D(cand(equipLoc="INVTYPE_WEAPON", ilvl=15), wf) == 5
    worn[16], worn[17] = w(ilvl=20, equipLoc="INVTYPE_2HWEAPON"), None
    assert D(cand(equipLoc="INVTYPE_SHIELD", ilvl=40), wf) is None  # no off-hand with a two-hander
    assert D(cand(equipLoc="INVTYPE_WEAPON", ilvl=40), wf) is None  # one-hander vs two-hander: not comparable
    assert D(cand(equipLoc="INVTYPE_TABARD", ilvl=40), wf) is None and D(cand(equipLoc="", ilvl=40), wf) is None
    # Client wiring: Gear.Check reads what you wear through ItemLocation.
    g.worn[1] = T(rt, {"id": 9001, "ilvl": 20})
    g.itemdb[9001] = T(rt, {"equipLoc": "INVTYPE_HEAD", "classID": 4, "subclassID": 3})
    assert ns.Gear.Check(900, "item:900", True) == 5  # mail helm 25 vs mail 20
    assert ns.Gear.Check(904, "item:904", True) is None  # cloth hat vs mail


def test_bag_scan_tags_and_panel():
    rt, ns, g = boot(login=False)
    g.contents[0] = rt.eval("""{ size = 6,
      [1] = { itemID = 100, stackCount = 10 }, [2] = { itemID = 200, stackCount = 1, isBound = true },
      [3] = { itemID = 500, stackCount = 3 }, [4] = { itemID = 800, stackCount = 5 },
      [5] = { itemID = 100, stackCount = 2, isBound = true }, [6] = { itemID = 4242, stackCount = 1, quest = true } }""")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    bag = ns.bag
    assert bag["items"][100].n == 12 and bag["items"][100].b == 2 and bag.verdicts[100].kind == "ah"
    assert bag.verdicts[100].bound.kind == "vendor" and bag.verdicts[100].n == 10
    assert bag.verdicts[4242].why == "quest" and bag.verdicts[800].why == "consumable"
    assert bag.verdicts[200].kind == "keep" and bag.verdicts[200].why == "upgrade"  # empty chest slot, usable
    assert ns.Rec().bags[100][1] == 12 and ns.Rec().bagsAt == g.serverTime
    # Tags: hooked UpdateItems paints our overlay on each button
    cb = g.ContainerFrameCombinedBags
    g.contents[-1] = rt.eval("{ size = 1, [1] = { itemID = 100, stackCount = 1 } }")  # the keyring: never scanned
    cb.buttons = rt.table(g.MakeButton("item", 1, 0), g.MakeButton("item", 3, 0), g.MakeButton("item", 9, 0),
                          g.MakeButton("item", 5, 0), g.MakeButton("item", 1, -1))
    calls = g.infoCalls
    cb.UpdateItems(cb)
    assert cb.painted == 1  # Blizzard's original still runs
    assert g.infoCalls == calls  # a fresh scan is the truth: no per-slot API calls
    ov = list(g.overlaysOf(cb.buttons[1]).values())
    assert len(ov) == 1 and strip(ov[0].text.text) == "BW"
    ov3 = list(g.overlaysOf(cb.buttons[2]).values())
    assert strip(ov3[0].text.text) == "V"
    assert not list(g.overlaysOf(cb.buttons[3]).values())  # empty slot
    assert strip(list(g.overlaysOf(cb.buttons[4]).values())[0].text.text) == "V"  # the soulbound cloth: vendor
    assert not list(g.overlaysOf(cb.buttons[5]).values())  # keyring slot: no tag
    # After a BAG_UPDATE the slots are checked; a moved item rescans once. The keyring never forces a rescan.
    before = ns.bag
    g.fire("BAG_UPDATE", -1)
    cb.UpdateItems(cb)
    assert g.rawequal(ns.bag, before) and g.infoCalls > calls
    g.contents[0].size = 9
    g.contents[0][9] = rt.eval("{ itemID = 500, stackCount = 1 }")
    g.fire("BAG_UPDATE", 0)
    cb.UpdateItems(cb)
    assert not g.rawequal(ns.bag, before) and strip(list(g.overlaysOf(cb.buttons[3]).values())[0].text.text) == "V"
    g.contents[0][9] = None
    g.fire("BAG_UPDATE_DELAYED")
    g.runAfters()
    assert not list(g.overlaysOf(cb.buttons[3]).values())[0].shown
    g.SlashCmdList.APPRAISER("tags off")
    assert ov[0].shown is False and ns.db.tags is False
    cb.UpdateItems(cb)
    assert ov[0].shown is False
    g.SlashCmdList.APPRAISER("tags on")
    assert ov[0].shown is True
    # Window lines
    rows, footer = ns.Panel.BagLines(ns.bag)
    assert "AH Blackwater ~" in strip(rows[1]) and "the rest lower" in strip(rows[1]) and "2 soulbound: vendor 20c" in strip(rows[1])
    assert strip(footer).startswith("AH ") and "keep 3" in strip(footer)
    g.SlashCmdList.APPRAISER("")
    assert ns.Panel.frame.shown and ns.db.tab == "bags"
    g.SlashCmdList.APPRAISER("worth")
    assert ns.db.tab == "worth"
    rows, footer = ns.Panel.WorthLines(ns.db, ns.me, g.serverTime)
    assert strip(rows[1]).startswith("Oannes Pazuzu - Camelot") and "bank —" in strip(rows[2]) and "auctions —" in strip(rows[2])
    assert "all characters" in strip(footer)
    assert "Horde 3h" in strip(ns.Panel.PriceAge(g.serverTime)) and "Blackwater 6h" in strip(ns.Panel.PriceAge(g.serverTime))
    # keep / triage pins
    g.SlashCmdList.APPRAISER("triage item:800")
    assert ns.Rec().keep[800] is False and ns.bag.verdicts[800].kind == "vendor"
    g.SlashCmdList.APPRAISER("triage item:800")
    assert ns.Rec().keep[800] is None
    g.SlashCmdList.APPRAISER("keep item:100")
    assert ns.bag.verdicts[100].why == "pinned"
    # Late item data: one coalesced rescan for an item in your bags, none for the AH's stream of other items
    n = len(g.afters)
    g.fire("GET_ITEM_INFO_RECEIVED", 31337, True)
    assert len(g.afters) == n
    g.fire("GET_ITEM_INFO_RECEIVED", 200, True)
    g.fire("GET_ITEM_INFO_RECEIVED", 100, True)
    assert len(g.afters) == n + 1
    g.afters[n + 1]()
    # /appraiser forget: another character's record goes; yours stays
    ns.db.chars["Alt Toon - Camelot"] = rt.table()
    g.SlashCmdList.APPRAISER("forget alt")
    assert ns.db.chars["Alt Toon - Camelot"] is None
    g.SlashCmdList.APPRAISER("forget Oannes Pazuzu - Camelot")
    assert ns.db.chars["Oannes Pazuzu - Camelot"] is not None and "playing" in g.printed[len(g.printed)]


def test_orrery_menu_runs_the_slash_paths():
    """ADR 0003 rule 3: every Orrery row runs the same Do() as /appraiser: same state, same chat line."""
    rt, ns, g = boot()
    regs = list(g.REG.values())
    assert len(regs) == 1 and regs[0].e == "Orrery.Register" and regs[0].spec.addon == "Appraiser"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    assert list(opts) == ["Bag tags", "Reward chat line", "Window: bags", "Window: net worth", "Window: session",
                          "New session"], list(opts)
    assert opts["Bag tags"].get() is True and opts["Reward chat line"].get() is True

    def said(n):
        return "\n".join(list(g.printed.values())[n:])

    n = len(g.printed)
    opts["Bag tags"].set(False)
    assert ns.db.tags is False and opts["Bag tags"].get() is False and "bag tags off" in said(n)
    n = len(g.printed)
    opts["Bag tags"].set(True)
    assert ns.db.tags is True and "bag tags on" in said(n)
    n = len(g.printed)
    opts["Reward chat line"].set(False)
    assert ns.db.questChat is False and opts["Reward chat line"].get() is False and "reward chat line off" in said(n)
    n = len(g.printed)
    opts["Reward chat line"].set(True)
    assert ns.db.questChat is True and "reward chat line on" in said(n)
    for label, tab in (("Window: net worth", "worth"), ("Window: session", "session"), ("Window: bags", "bags")):
        opts[label].run()
        assert ns.Panel.frame.shown and ns.db.tab == tab, label
    before = ns.session
    n = len(g.printed)
    opts["New session"].run()
    assert not g.rawequal(ns.session, before) and "new session started" in said(n)
    shown = ns.Panel.frame.shown
    regs[0].spec.open()  # Open = /appraiser (window toggle)
    assert ns.Panel.frame.shown != shown


def test_one_scan_per_burst():
    """SPEC performance: bag and equipment events in one frame share one scan; what you wear is read once per scan;
    usability is asked only for gear and consumables."""
    rt, ns, g = boot(login=False)
    g.contents[0] = rt.eval("""{ size = 4, [1] = { itemID = 900, stackCount = 1 }, [2] = { itemID = 906, stackCount = 1 },
      [3] = { itemID = 100, stackCount = 5 }, [4] = { itemID = 800, stackCount = 1 } }""")
    g.worn[1] = T(rt, {"id": 9001, "ilvl": 20})
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert g.levelCalls == 1  # two helmets, one look at your head slot
    assert g.canUseCalls == 3  # two helmets and the potion; not the cloth
    first = ns.bag
    n = len(g.afters)
    g.fire("BAG_UPDATE_DELAYED")
    g.fire("PLAYER_EQUIPMENT_CHANGED", 1, False)
    g.fire("BAG_UPDATE_DELAYED")
    assert len(g.afters) == n + 1 and g.rawequal(ns.bag, first)  # one update queued, nothing scanned yet
    g.runAfters()
    assert not g.rawequal(ns.bag, first) and g.levelCalls == 2
    g.contents[0][4] = rt.eval("{ itemID = 802, stackCount = 1 }")  # a potion you can't use is triaged, not kept
    g.fire("BAG_UPDATE_DELAYED")
    g.runAfters()
    assert ns.bag.verdicts[802].kind == "vendor"


def test_snapshots_bank_mail_auctions():
    rt, ns, g = boot()
    g.contents[6] = rt.eval("{ size = 2, [1] = { itemID = 100, stackCount = 4 }, [2] = { itemID = 200, stackCount = 1 } }")
    g.contents[15] = rt.eval("{ size = 1, [1] = { itemID = 500, stackCount = 2 } }")
    g.fire("BANKFRAME_OPENED")
    rec = ns.Rec()
    assert rec.bank[100][1] == 4 and rec.bankAt == g.serverTime and ns.db.account.bank[500][1] == 2
    g.fire("BANKFRAME_CLOSED")
    g.inbox = rt.eval("""{ { money = 500, items = { { 100, 3 }, { 777, 20, true } } },
                           { cod = 200, items = { { 201, 1 } } } }""")  # 777: a currency attachment
    g.fire("MAIL_SHOW")
    assert rec.mailAt is None  # the inbox isn't loaded at MAIL_SHOW
    g.fire("MAIL_INBOX_UPDATE")
    assert rec.mail[100][1] == 3 and rec.mail[201] is None and rec.mail[777] is None and rec.mailMoney == 500
    assert rec.mailCODs[1].cod == 200 and rec.mailCODs[1]["items"][201][1] == 1 and rec.mailCOD is None
    assert rec.mailPartial is False
    g.fire("MAIL_CLOSED")
    g.inboxTotal = 99
    g.fire("MAIL_INBOX_UPDATE")  # outside a mailbox visit: ignored
    assert rec.mailPartial is False
    now = g.serverTime
    g.owned = rt.eval("""{ { status = 0, quantity = 5, itemKey = { itemID = 100 }, timeLeftSeconds = 3600 },
                          { status = 1, quantity = 2, itemKey = { itemID = 100 } } }""")
    g.fire("OWNED_AUCTIONS_UPDATED")  # no auction house open: whatever list this is, it isn't one house's
    assert rec.auctions is None
    g.depositQuote = 4500  # Blackwater's deposit quote
    g.fire("AUCTION_HOUSE_SHOW")
    saved = g.owned
    g.owned = rt.table()
    g.fire("OWNED_AUCTIONS_UPDATED")  # the visit's first list arrives empty: not trusted
    assert rec.auctions is None
    g.owned = saved
    g.fire("OWNED_AUCTIONS_UPDATED")
    rows = rec.auctions[117].rows
    assert len(rows) == 1 and rows[1][1] == 100 and rows[1][2] == 5 and rows[1][3] == now + 3600  # sold rows: money is in mail
    g.fire("AUCTION_HOUSE_CLOSED")
    g.depositQuote = 900  # now the Horde house
    g.fire("AUCTION_HOUSE_SHOW")
    g.owned = rt.eval("{ { status = 0, quantity = 2, itemKey = { itemID = 200 } } }")  # no time left given: 24 h
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert rec.auctions[114].rows[1][3] == now + 86400 and rec.auctions[117].rows[1][2] == 5  # both houses kept
    live = ns.Inventory.LiveAuctions(rec.auctions, now)[0]
    assert live[100][1] == 5 and live[200][1] == 2
    assert ns.Inventory.LiveAuctions(rec.auctions, now + 4000)[0][100] is None
    g.owned = rt.table()
    g.fire("OWNED_AUCTIONS_UPDATED")  # empty later in the visit: everything here sold or was cancelled
    assert len(rec.auctions[114].rows) == 0 and len(rec.auctions[117].rows) == 1
    g.fire("AUCTION_HOUSE_CLOSED")
    assert ns.House.Detect() == (114, "deposit")
    g.depositQuote = None  # no quote: a Blackwater town by name, else the faction's house
    g.zone = "Booty Bay"
    assert ns.House.Detect() == (117, "zone")
    g.zone = "Barrens"
    assert ns.House.Detect() == (114, "faction")


def test_earnings_and_transfer_gate():
    rt, ns, g = boot(login=False)
    g.contents[0] = rt.eval("{ size = 5, [1] = { itemID = 100, stackCount = 1 } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    s = ns.session

    def bags():
        g.fire("BAG_UPDATE_DELAYED")
        g.runAfters()
    g.money = 10500
    g.fire("PLAYER_MONEY")  # money still arriving right after login: baseline only
    g.contents[0][4] = rt.eval("{ itemID = 500, stackCount = 1 }")  # so are the bags
    bags()
    assert s.money == 0 and s["items"] == 0
    g.clock = g.clock + 6
    g.money = 11000
    g.fire("PLAYER_MONEY")
    assert s.money == 500 and s.zones["Barrens"].e == 500
    g.contents[0][2] = rt.eval("{ itemID = 100, stackCount = 1 }")  # loot one more cloth: the 2nd unit sells at 900 (BW cap 2)
    bags()
    assert s["items"] == 900
    g.fire("MAIL_SHOW")  # a transfer window: taking mail is not earning
    g.contents[0][3] = rt.eval("{ itemID = 100, stackCount = 5 }")
    g.money = 21000
    g.fire("PLAYER_MONEY")
    bags()
    assert s.money == 500 and s["items"] == 900
    g.fire("MAIL_CLOSED")
    g.contents[0][3] = None  # bag change right after closing: still a transfer (linger)
    bags()
    assert s["items"] == 900
    g.clock = g.clock + 5
    g.contents[0][5] = rt.eval("{ itemID = 7000, stackCount = 1 }")  # a bag looted: earned
    bags()
    assert s["items"] == 900 + 2000
    g.contents[0][5] = None  # ...and equipped: it moved, nothing was lost
    g.equippedBags[31] = 7000
    bags()
    assert s["items"] == 2900
    g.contents[0][2] = None  # used or destroyed later: counts as spent (2 cloth -> 1 loses the 900 unit)
    bags()
    assert s["items"] == 2000
    g.contents[0][1] = None  # the last cloth leaves too: the item is gone from the counts
    bags()
    assert s["items"] == 1100
    # time per zone
    g.serverTime = g.serverTime + 600
    g.zone = "Ashenvale"
    g.fire("ZONE_CHANGED_NEW_AREA")
    assert s.zones["Barrens"].t == 600 and s.zone == "Ashenvale"
    g.serverTime = g.serverTime + 60
    g.tickers[1]()
    assert s.zones["Ashenvale"].t == 60
    rows, _ = ns.Panel.SessionLines(ns.Rec())
    assert strip(rows[1]).startswith("This session 11m") and "Barrens" in strip(rows[3])
    # reload inside the gap continues; a long gap archives; a session with no played time isn't history
    rec = ns.Rec()
    s2 = ns.Session.Resume(rec, g.serverTime + 30, "Ashenvale")
    assert g.rawequal(s2, s)
    s3 = ns.Session.Resume(rec, g.serverTime + 5000, "Durotar")
    assert not g.rawequal(s3, s) and rec.sessions[1].dur == 660 and rec.sessions[1].money == 500
    s4 = ns.Session.Resume(rec, g.serverTime + 10000, "Durotar")
    assert not g.rawequal(s4, s3) and len(rec.sessions) == 1  # s3 was never played
    g.serverTime = g.serverTime + 10100
    g.SlashCmdList.APPRAISER("newsession")  # s4's 100 s up to now count
    assert len(rec.sessions) == 2 and rec.sessions[1].dur == 100 and not g.rawequal(ns.session, s4)


def test_reward_picker():
    rt, ns, g = boot()
    g.choices = rt.eval("""{
      { name = "Robe", id = 200, usable = true },
      { name = "Cloak", id = 201, usable = true },
      { name = "Cloth", id = 100, count = 3, usable = true },
      { name = "Coins", id = 100, count = 50, lootType = 1 },  -- a currency choice: never valued as an item
    }""")
    rf = g.QuestInfoFrame.rewardsFrame
    rf.RewardButtons = rt.table(g.MakeButton("choice", 1), g.MakeButton("choice", 2), g.MakeButton("choice", 3),
                                g.MakeButton("choice", 4), g.MakeButton("reward", 1))
    g.QuestFrameRewardPanel.shown = True
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert g.displayed == 1  # Blizzard's function still ran
    assert g.QuestInfoFrame.itemChoice == 0  # never chooses for you
    ov = {i: list(g.overlaysOf(rf.RewardButtons[i]).values())
          for i in (1, 2, 3, 4)}
    assert not ov[4]  # a fixed reward isn't a choice
    l1, l3 = strip(ov[1][0].line.text), strip(ov[3][0].line.text)
    assert l3.startswith("BEST 23s AH Blackwater") and ov[3][0].tint.shown is True  # 2 x 900 + 500
    assert l1.startswith("3s vendor") and ov[1][0].tint.shown is False
    assert strip(ov[1][0].mark.text) == "UP (empty slot)" and strip(ov[3][0].mark.text) == ""
    assert strip(ov[2][0].mark.text) == "UP (empty slot)"
    chat = [p for p in g.printed.values() if "best value" in p]
    assert len(chat) == 1 and "item:100" in chat[0] and "upgrade" in chat[0]
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)  # repainted (QUEST_ITEM_UPDATE etc.): no second chat line
    g.fire("QUEST_ITEM_UPDATE")
    assert len([p for p in g.printed.values() if "best value" in p]) == 1
    # Leaving the reward page without QUEST_FINISHED: another template, or the panel hiding
    g.QuestInfo_Display(g.QUEST_TEMPLATE_DETAIL)
    assert ov[1][0].shown is False and ov[3][0].shown is False
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert ov[1][0].shown is True
    g.QuestFrameRewardPanel.hooks.OnHide(g.QuestFrameRewardPanel)
    assert ov[1][0].shown is False
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    g.fire("QUEST_FINISHED")
    assert ov[1][0].shown is False
    # The detail page and the quest log never get labels
    g.QuestInfo_Display(g.QUEST_TEMPLATE_DETAIL)
    assert ov[1][0].shown is False
    g.QuestFrameRewardPanel.shown = False
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert ov[1][0].shown is False
    # BoP reward valued without its AH number; quest chat off
    g.QuestFrameRewardPanel.shown = True
    g.SlashCmdList.APPRAISER("quest off")
    g.choices = rt.eval("{ { name = 'Ring', id = 301, usable = true }, { name = 'Wand', id = 400, usable = true } }")
    n = len(g.printed)
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert strip(ov[1][0].line.text).startswith("BEST 2s vendor") and len(g.printed) == n
    # Quest-bound by the data flag, bound by the client's bindType: both valued without the AH
    g.choices = rt.eval("{ { name = 'Q', id = 302, usable = true }, { name = 'B', id = 303, usable = true } }")
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert strip(ov[1][0].line.text) == "BEST 1s vendor" and strip(ov[2][0].line.text) == "1s vendor"
    # Choices still loading: values are painted, but no BEST and no chat line until all of them are in
    g.SlashCmdList.APPRAISER("quest on")
    g.choices = rt.eval("{ { name = 'Robe', id = 200, usable = true }, { id = 100, count = 3, usable = true } }")
    n = len(g.printed)
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    l1, l2 = strip(ov[1][0].line.text), strip(ov[2][0].line.text)
    assert l1 == "3s vendor" and l2 == "23s AH Blackwater" and ov[2][0].tint.shown is False and len(g.printed) == n
    g.choices[2].name = "Cloth"  # its item data arrived (QUEST_ITEM_UPDATE)
    g.fire("QUEST_ITEM_UPDATE")
    assert strip(ov[2][0].line.text).startswith("BEST 23s") and len(g.printed) == n + 1
    # A single choice is no choice
    g.choices = rt.eval("{ { name = 'Ring', id = 301, usable = true } }")
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)
    assert ov[1][0].shown is False


def test_secret_guards():
    """Every game value may come back secret (P-017): nothing errors, the value is skipped."""
    rt, ns, g = boot(login=False)
    V = ns.Value
    assert V.Num(g.SECRET_NUM) is None and V.Str(g.SECRET_STR) is None and V.Bool(g.SECRET_BOOL) is None
    assert V.Num(3) == 3 and V.Str("a") == "a" and V.Bool(True) is True and V.Bool(1) is False
    g.playerName = g.SECRET_STR
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert ns.me is None and ns.Rec() is None  # no key, nothing stored
    rt, ns, g = boot(login=False)
    g.contents[0] = rt.eval("{ size = 3 }")
    g.contents[0][1] = rt.eval("function(S) return { itemID = S, stackCount = 1 } end")(g.SECRET_NUM)
    g.contents[0][2] = rt.eval("function(S) return { itemID = 100, stackCount = S } end")(g.SECRET_NUM)
    g.contents[0][3] = rt.eval("function(S) return { itemID = 100, stackCount = 2, isBound = S } end")(g.SECRET_BOOL)
    g.zone = g.SECRET_STR
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert ns.bag["items"][100].n == 2 and ns.bag["items"][100].b == 0
    assert ns.session.zone == "?"
    g.money = g.SECRET_NUM
    g.fire("PLAYER_MONEY")
    assert ns.session.money == 0
    g.choices = rt.eval("function(S) return { { name = S, id = S, usable = S, count = S }, { name = 'x', id = 100, count = S } } end")(g.SECRET_NUM)
    g.QuestFrameRewardPanel.shown = True
    g.QuestInfo_Display(g.QUEST_TEMPLATE_REWARD)  # one choice left after dropping the secret: no labels, no error
    profs_secret = rt.eval("function(S) profs = { 1 }; profIndex = { [1] = { name = 'E', rank = S, line = 333 } } end")
    profs_secret(g.SECRET_NUM)
    assert ns.EnchantingSkill() is None
    g.inbox = rt.eval("function(S) return { { money = S, items = { { S, 3 } } } } end")(g.SECRET_NUM)
    g.fire("MAIL_SHOW")
    g.fire("MAIL_INBOX_UPDATE")
    assert ns.Rec().mailMoney == 0 and ns.Rec().mail[100] is None


def test_enchanting_skill_and_context():
    rt, ns, g = boot(login=False)
    rt.execute("profs = { 1, 2 }; profIndex = { [1] = { name = 'T', rank = 50, line = 197 }, [2] = { name = 'E', rank = 40, line = 2940, mod = 5 } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert ns.EnchantingSkill() == 45 and ns.Ctx().deSkill == 45 and ns.Rec().de == 45


def test_without_price_data():
    """No Data/Values.lua (fresh clone): vendor-only verdicts from the client, and the window says why."""
    rt, ns, g = boot(with_values=False, login=False)
    g.contents[0] = rt.eval("{ size = 2, [1] = { itemID = 999, stackCount = 2 }, [2] = { itemID = 100, stackCount = 1 } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    v = ns.bag.verdicts
    assert v[999].kind == "vendor" and v[999].value == 66 and v[100].why == "novalue"
    assert "no price data" in strip(ns.Panel.PriceAge(g.serverTime))


FORBIDDEN = ["UseContainerItem", "PickupContainerItem", "GetQuestReward", "CompleteQuest", "SellAllJunkItems",
             "PlaceAuctionBid", "PostItem", "PostCommodity", "SendMail", "TakeInboxItem", "TakeInboxMoney", "AutoLootMailItem",
             "SplitContainerItem", "DeleteCursorItem", "ConfirmBindOnUse", "itemChoice =", "QueryOwnedAuctions",
             "SendBrowseQuery", "SearchForItemKeys", "SendSearchQuery", "SetOverrideBinding", "SecureActionButtonTemplate"]


def test_static_no_actions_and_secret_order():
    """Labels only (D-008): no call that sells, uses, takes, buys, posts, queries or picks. And no comparison with
    "" except on a value that has just been through Str (P-017)."""
    for f in FILES:
        src = (ROOT / f).read_text()
        code = "\n".join(l.split("--")[0] for l in src.splitlines())
        for bad in FORBIDDEN:
            assert bad not in code, (f, bad)
        for i, l in enumerate(code.splitlines()):
            if '== ""' in l or '~= ""' in l:
                ok = ("Str(" in l or "if not z or z ==" in l or "name == \"\"" in l or "second ~= \"\"" in l
                      or "realm ~= \"\"" in l or "if cmd ==" in l or "if want ==" in l)  # want: the slash argument
                assert ok, (f, i + 1, l.strip())


def test_generated_values_smoke():
    path = ROOT / "Data" / "Values.lua"
    if not path.exists():
        print("skip: no generated Data/Values.lua")
        return
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    ns = rt.table()
    rt.execute("return loadstring(...)", path.read_text(encoding="utf-8"), "@Values.lua")("Appraiser", ns)
    for f in FILES:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(encoding="utf-8"), "@" + f)("Appraiser", ns)
    n = 0
    for id_ in list(ns.VALUES["items"].keys()):
        it = ns.Value.Decode(id_)
        assert it is not None and it.v is not None, id_
        total, e = ns.Value.Exit(id_, 1, rt.table_from({"deSkill": 300}))
        assert total >= 0 and e.kind in ("ah", "de", "vendor", "none")
        n += 1
    assert ns.VALUES.post is not None and ns.VALUES.post.min is not None
    print(f"generated values: {n} items decode")  # counts per exit kind would describe private data



def test_carry_plan_tag_and_glow():
    """D-012: items on the carry plan show $$$ in gold and a gold glow; bound slots keep their verdict; stale lists are ignored."""
    rt, ns, g = boot(login=False)
    g.contents[0] = rt.eval("""{ size = 3,
      [1] = { itemID = 100, stackCount = 10 }, [2] = { itemID = 500, stackCount = 3 },
      [3] = { itemID = 100, stackCount = 2, isBound = true } }""")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    rt.execute("CARRY_FOR = ...", ns)
    rt.execute("""CARRY_FOR.CARRY = { generated = "x", generatedAt = serverTime - 3600,
      items = { { id = 100, qty = 1, ask = 123456 } } }""")
    cb = g.ContainerFrameCombinedBags
    cb.buttons = rt.table(g.MakeButton("item", 1, 0), g.MakeButton("item", 2, 0), g.MakeButton("item", 3, 0))
    cb.UpdateItems(cb)
    o1 = list(g.overlaysOf(cb.buttons[1]).values())[0]
    assert strip(o1.text.text) == "$$$" and "ffffd100" in o1.text.text, o1.text.text
    assert g.rawget(o1, "glow") and o1.glow.shown
    o2 = list(g.overlaysOf(cb.buttons[2]).values())[0]
    assert strip(o2.text.text) == "V" and not g.rawget(o2, "glow")                      # not on the plan: its verdict, no glow
    o3 = list(g.overlaysOf(cb.buttons[3]).values())[0]
    assert strip(o3.text.text) == "V" and not g.rawget(o3, "glow")                      # soulbound slot of a plan item: can't post
    rows, footer = ns.Panel.BagLines(ns.bag)
    row = [strip(r) for r in rows.values() if "plan: post at BW" in strip(r)]
    assert len(row) == 1 and row[0].startswith("[$$$]") and "plan: post at BW 12g 34s" in row[0], row
    g.SlashCmdList.APPRAISER("tags off")
    assert o1.shown is False
    g.SlashCmdList.APPRAISER("tags on")
    g.serverTime = g.serverTime + 36 * 3600                                # the list goes stale: glow and $$$ drop
    cb.UpdateItems(cb)
    assert strip(o1.text.text) == "BW" and o1.glow.shown is False
    rows, footer = ns.Panel.BagLines(ns.bag)
    assert "plan list stale" in strip(footer)


def test_carry_edits_overlay():
    """Wuwei D-082: WuweiDB.carryEdits (another addon's saved variable: untrusted) adds and removes carry items; edits at or
    before the list's editsThrough are ignored; junk entries never raise; the cached set follows the edits."""
    rt, ns, g = boot(login=False)
    rt.execute("CARRY_FOR = ...", ns)
    rt.execute("""CARRY_FOR.CARRY = { generated = "x", generatedAt = serverTime - 3600,
      items = { { id = 100, qty = 1, ask = 1 }, { id = 200, qty = 1, ask = 1 } } }""")
    first = lambda r: r[0] if isinstance(r, tuple) else r
    ids = lambda: sorted(int(k) for k in (first(ns.Tags.Carry()) or {}).keys())
    assert ids() == [100, 200]
    rt.execute("WuweiDB = { carryEdits = { [300] = { ts = serverTime - 60, added = true }, [100] = { ts = serverTime - 50, removed = true } } }")
    assert ids() == [200, 300]                                                    # signature changed: set rebuilt
    rt.execute("WuweiDB.carryEdits[400] = { ts = serverTime - 10, added = true }")
    assert ids() == [200, 300, 400]
    rt.execute("WuweiDB.carryEdits[100].removed = nil")                           # same count and newest ts: edits are cheap-signed
    rt.execute("WuweiDB.carryEdits[100].ts = serverTime - 5")
    assert ids() == [100, 200, 300, 400]
    # editsThrough: edits at or before it were merged into the export
    rt.execute("CARRY_FOR.CARRY.editsThrough = serverTime - 10")
    assert ids() == [100, 200]
    rt.execute("CARRY_FOR.CARRY.editsThrough = nil")
    # untrusted shapes: wrong types, junk ids, junk ts, non-tables
    rt.execute("""WuweiDB.carryEdits = { [500] = "x", ["y"] = { ts = serverTime, added = true }, [600] = { ts = "now", added = true },
      [700] = { ts = serverTime, added = "yes" }, [800] = { ts = serverTime, removed = 1 }, [200] = { ts = 0/0, removed = true } }""")
    assert ids() == [100, 200]
    rt.execute("WuweiDB.carryEdits = 5")
    assert ids() == [100, 200]
    rt.execute("WuweiDB = nil")
    assert ids() == [100, 200]
    # a hand edit refreshes a stale list's age; no list at all but a live add still works
    rt.execute("CARRY_FOR.CARRY.generatedAt = serverTime - 40 * 3600")
    assert first(ns.Tags.Carry()) is None
    rt.execute("WuweiDB = { carryEdits = { [900] = { ts = serverTime - 60, added = true } } }")
    assert ids() == [100, 200, 900]
    rt.execute("CARRY_FOR.CARRY = nil")
    assert ids() == [900]
    rt.execute("WuweiDB = nil")
    assert first(ns.Tags.Carry()) is None


POLESTAR_MOCK = """
needed, messages, asked = { [100] = true }, {}, 0
Polestar = { API = { version = VERSION, IsItemNeeded = function(id)
  asked = asked + 1
  if MODE == "error" then error("boom") end
  if MODE == "nonbool" then return 1 end
  if MODE == "secret" then return SECRET_BOOL end
  return needed[id] == true
end }, On = function(m, h) messages[#messages + 1] = { m = m, h = h } return #messages end, Off = function() end }
"""


def test_polestar_keep():
    """D-013: a Polestar-needed item is keep ("a quest needs it") over AH/DE/vendor and `triage`; absent, another API version,
    an erroring or non-boolean answer = no change; the rescan follows QUEST_LOG_UPDATE and Polestar's messages."""
    def scene(setup):
        rt, ns, g = boot(login=False)
        g.contents[0] = rt.eval("{ size = 3, [1] = { itemID = 100, stackCount = 10 }, [2] = { itemID = 800, stackCount = 5 }, [3] = { itemID = 500, stackCount = 3 } }")
        if setup:
            rt.execute("VERSION, MODE = %s, %s" % setup)
            rt.execute(POLESTAR_MOCK)
        g.fire("PLAYER_ENTERING_WORLD", True, False)
        return rt, ns, g

    # absent: item 100 is an AH sale as before
    rt, ns, g = scene(None)
    assert ns.bag.verdicts[100].kind == "ah" and not ns.Polestar.Available() and ns.Polestar.Needed(100) is False
    g.fire("QUEST_LOG_UPDATE")
    n = len(g.afters)
    g.fire("QUEST_LOG_UPDATE")
    assert len(g.afters) == n                                  # no Polestar: a quest log event costs no scan
    # present, version 1: kept, with the reason on the Bags row and the K tag
    rt, ns, g = scene((1, '"ok"'))
    v = ns.bag.verdicts[100]
    assert v.kind == "keep" and v.why == "polestar", (v.kind, v.why)
    assert ns.bag.verdicts[500].kind != "keep" or ns.bag.verdicts[500].why != "polestar"
    assert ns.bag.verdicts[800].why == "consumable"           # other rules untouched
    rows, footer = ns.Panel.BagLines(ns.bag)
    assert any("keep: a quest needs it (Polestar)" in strip(r) for r in rows.values())
    cb = g.ContainerFrameCombinedBags
    cb.buttons = rt.table(g.MakeButton("item", 1, 0))
    cb.UpdateItems(cb)
    assert strip(list(g.overlaysOf(cb.buttons[1]).values())[0].text.text) == "K"
    # `/appraiser triage` does not override a quest need
    g.SlashCmdList.APPRAISER("triage item:100")
    assert ns.bag.verdicts[100].why == "polestar"
    # the quest is handed in: QUEST_LOG_UPDATE (and a Polestar message) rescans, the verdict returns to the AH
    rt.execute("needed[100] = nil")
    g.fire("QUEST_LOG_UPDATE")
    g.runAfters()
    assert ns.bag.verdicts[100].kind == "ah"
    rt.execute("needed[100] = true")
    msgs = [rt.eval("messages[%d].m" % i) for i in (1, 2, 3)]
    assert msgs == ["GUIDE_CHANGED", "STEP_CHANGED", "TABS_CHANGED"], msgs
    rt.execute("messages[2].h('x')")                            # a Polestar message queues one rescan
    g.runAfters()
    assert ns.bag.verdicts[100].why == "polestar"
    # another API version, an erroring or odd answer: ignored
    for setup in ((2, '"ok"'), (1, '"error"'), (1, '"nonbool"'), (1, '"secret"')):
        rt, ns, g = scene(setup)
        assert ns.bag.verdicts[100].kind == "ah", setup
    rt, ns, g = scene((1, '"ok"'))
    rt.execute("Polestar.API.IsItemNeeded = nil")
    assert ns.Polestar.Needed(100) is False
    rt.execute("Polestar = { API = 5 }")
    assert ns.Polestar.Needed(100) is False and ns.Polestar.Available() is False
    rt.execute("Polestar = nil")
    assert ns.Polestar.Needed(100) is False


TESTS = [test_value_exits_and_caps, test_post_deposit_minimum, test_value_disenchant_gate_and_binding, test_verdicts,
         test_net_worth_parts_share_one_cap, test_all_characters_valued_together, test_upgrades,
         test_bag_scan_tags_and_panel, test_sell_through_break_even, test_one_scan_per_burst, test_snapshots_bank_mail_auctions,
         test_earnings_and_transfer_gate, test_reward_picker, test_secret_guards, test_enchanting_skill_and_context,
         test_static_no_actions_and_secret_order, test_without_price_data,
         test_orrery_menu_runs_the_slash_paths, test_carry_plan_tag_and_glow, test_carry_edits_overlay, test_polestar_keep]

# Every safety guard, broken one at a time in memory. The suite must fail on each.
MUTANTS = [
    ("bound items get AH", "Value.lua", "if not ctx.bound and not Value.Has(it.f, Value.FLAG_BOP) then",
     "if not Value.Has(it.f, Value.FLAG_BOP) then"),
    ("BoP flag ignored", "Value.lua", "if not ctx.bound and not Value.Has(it.f, Value.FLAG_BOP) then", "if not ctx.bound then"),
    ("no DE skill gate", "Value.lua", "ctx.deSkill >= (it.k or 1)", "true"),
    ("noVendor ignored", "Value.lua", "local vend = (not ctx.noVendor) and it.v or 0", "local vend = it.v or 0"),
    ("Num secret test", "Value.lua", "function Value.Num(v)\n  if issecretvalue and issecretvalue(v) then return nil end",
     "function Value.Num(v)"),
    ("Str secret test", "Value.lua", "function Value.Str(v)\n  if issecretvalue and issecretvalue(v) then return nil end",
     "function Value.Str(v)"),
    ("Bool secret test", "Value.lua", "function Value.Bool(v)\n  if issecretvalue and issecretvalue(v) then return nil end",
     "function Value.Bool(v)"),
    ("AH minimum gain", "Inventory.lua", "total - floorTotal < max(Value.MIN_GAIN, Value.MIN_PCT * floorTotal)", "false"),
    ("quest items not kept", "Inventory.lua", 'if r.quest then return { kind = "keep", why = "quest", value = 0 } end', ""),
    ("pinned triage ignored", "Inventory.lua", "if pin ~= false then", "if true then"),
    ("sold auctions counted", "Inventory.lua", "Num(a.status) == active", "true"),
    ("COD charge ignored", "Inventory.lua", "max(0, (vals[c.key] or 0) - c.cod)", "(vals[c.key] or 0)"),
    ("COD mail negative", "Inventory.lua", "max(0, (vals[c.key] or 0) - c.cod)", "(vals[c.key] or 0) - c.cod"),
    ("currency attachments", "Inventory.lua", " and Bool(isCurrency) == false then", " then"),
    ("expired auction rows", "Inventory.lua", "not (now and type(exp) == \"number\" and exp <= now)", "true"),
    ("day-old auction snapshot", "Inventory.lua", "(not now or now - snap.at <= Inventory.MAX_LISTING)", "true"),
    ("bound units valued apart", "Inventory.lua", "if b > 0 and b < r.n then", "if false then"),
    ("no-vendor minimum gain", "Inventory.lua", 'v.kind, v.why, v.value = "keep", "cheap", 0', "v.kind, v.house = e.kind, e.house"),
    ("unusable consumables kept", "Inventory.lua", "r.consumable = not Gear or Gear.CanUse(id) ~= false", "r.consumable = true"),
    ("usability asked for everything", "Inventory.lua", "if Gear and equipLoc and Gear.SLOTS[equipLoc] then",
     "if Gear then Gear.CanUse(id) end\n  if Gear and equipLoc and Gear.SLOTS[equipLoc] then"),
    ("equipped bags not carried", "Inventory.lua", "if inv and inv > 19 then", "if false then"),
    ("grand total per character skill", "Inventory.lua", "{ deSkill = best, houses = ctx.houses }", "{ houses = ctx.houses }"),
    ("post minimum ignored", "Value.lua", "local got = take * s.a - Value.PostSurcharge(it.v, s.h, take, s.p)", "local got = take * s.a"),
    ("what-if sell-through ignored", "Value.lua", "local a = x and (pw and Value.AhAt(it, h, pw) or (not pw and x.a))",
     "local a = x and x.a"),
    ("sell-through not per house", "Value.lua", 'if type(st) == "table" then st = st[house] end', 'if type(st) == "table" then st = nil end'),
    ("break-even at another house's rate", "Inventory.lua", "local now = Value.SellThrough(h)", "local now = Value.SellThrough(117)"),
    ("break-even on bound units", "Inventory.lua", 'if v.kind ~= "ah" and not bound and not ctx.p then', 'if v.kind ~= "ah" and not ctx.p then'),
    ("break-even past the cap", "Inventory.lua", "now < Value.BE_MAX and Wins(Value.BE_MAX)", "now < 0.95 and Wins(0.95)"),
    ("no star", "Inventory.lua", '  if v.be then return t[1] .. "*", t[2] end', ""),
    ("probe split", "House.lua", "if dep / (vendor * House.PROBE_QTY) >= House.PROBE_SPLIT then", "if false then"),
    ("unusable upgrades", "Gear.lua", "cand.usable ~= true or ", ""),
    ("armor type rule", "Gear.lua", "and (cand.subclassID or 0) < (low.subclassID or 0) then", "and false then"),
    ("off-hand with two-hander", "Gear.lua", "if slots[1] == 17 and mh and mh.equipLoc == TWO_HAND then return nil end", ""),
    ("two-hander vs one hand only", "Gear.lua", "for _, w in ipairs({ mh or false, oh or false }) do",
     "for _, w in ipairs({ mh or false }) do"),
    ("transfer gate (items)", "Session.lua", 'if b and s and not Settling() and not Session.InTransfer() then Session.Earn(s, "items"',
     'if b and s and not Settling() then Session.Earn(s, "items"'),
    ("transfer gate (money)", "Session.lua", 'if b and s and not Settling() and not Session.InTransfer() then Session.Earn(s, "money"',
     'if b and s and not Settling() then Session.Earn(s, "money"'),
    ("money settle", "Session.lua", 'if b and s and not Settling() and not Session.InTransfer() then Session.Earn(s, "money"',
     'if b and s and not Session.InTransfer() then Session.Earn(s, "money"'),
    ("transfer linger", "Session.lua", "(GetTime() - Session.closedAt) < Session.LINGER", "false"),
    ("removed items not valued", "Session.lua", "if new[id] == nil and o > 0 then d = d - valueOf(id, o) end", ""),
    ("login settle", "Session.lua", "return GetTime and GetTime() < Session.settleUntil or false", "return false"),
    ("session gap", "Session.lua", "now - s.last <= Session.GAP", "true"),
    ("unplayed sessions archived", "Session.lua", 'type(s.start) == "number" and Session.Duration(s) > 0 then', 'type(s.start) == "number" then'),
    ("newsession drops the last stretch", "Session.lua", "    Session.Tick(rec.session, now)\n", ""),
    ("reward page only", "Rewards.lua", "if not (ns.db and Rewards.Active()) then return end", "if not ns.db then return end"),
    ("reward template only", "Rewards.lua", "if template ~= nil and template == QUEST_TEMPLATE_REWARD then", "if true then"),
    ("one chat line", "Rewards.lua", "if text and Rewards.said ~= key then", "if text then"),
    ("off the reward page", "Rewards.lua", "Rewards.Refresh() else Rewards.Clear() end", "Rewards.Refresh() end"),
    ("reward panel hide", "Rewards.lua", 'QuestFrameRewardPanel:HookScript("OnHide", Rewards.Clear)', ""),
    ("BEST while loading", "Rewards.lua", "if loading then best = nil end", ""),
    ("chat while loading", "Rewards.lua", "if ns.db.questChat and not loading then", "if ns.db.questChat then"),
    ("loading choices counted", "Rewards.lua", "for _, c in ipairs(choices) do loading = loading or c.loading end", ""),
    ("BoP rewards", "Rewards.lua", "if it and (Value.Has(it.f, Value.FLAG_BOP) or Value.Has(it.f, Value.FLAG_QUEST)) then return true end", ""),
    ("currency choices", "Rewards.lua", "if lt == 0 then", "if true then"),
    ("client bindType", "Rewards.lua", "return bt == 1 or bt == 4", "return false"),
    ("tags off", "Tags.lua", "if show and b and scanned[b] and bag then", "if b and scanned[b] and bag then"),
    ("keyring rescans", "Tags.lua", "if show and b and scanned[b] and bag then", "if show and b and bag then"),
    ("API per slot on a fresh scan", "Tags.lua", "if bag.stale then", "if true then"),
    ("stale slots not checked", "Tags.lua", "if bag.stale then", "if false then"),
    ("soulbound slot tag", "Tags.lua", "if v and v.bound and boundSlot then v = v.bound end", ""),
    ("carry glow on a soulbound slot", "Tags.lua", "if carry and carry[id] and not boundSlot then", "if carry and carry[id] then"),
    ("stale carry list honoured", "Tags.lua", "if not at or not now or now - at > Tags.CARRY_STALE then return nil, true end", ""),
    ("worn not cached", "Gear.lua", "  if w == nil then\n", "  if true then\n"),
    ("two-hander vs unknown hand", "Gear.lua", "if type(w.ilvl) ~= \"number\" then return nil end", "if type(w.ilvl) ~= \"number\" then return cand.ilvl, true end"),
    ("dual-wield weaker hand", "Gear.lua", "if oh and OFF_WEAPON[oh.equipLoc] then slots = { 16, 17 } end", ""),
    ("one-hander vs shield", "Gear.lua", "if oh and OFF_WEAPON[oh.equipLoc] then", "if oh then"),
    ("mail outside a visit", "Core.lua", "if ns.Session.open.mail then Snapshot(\"mail\") end", "Snapshot(\"mail\")"),
    ("auctions without the AH open", "Core.lua", "if not ns.Session.open.ah then return end", ""),
    ("empty first list trusted", "Core.lua", "if n == 0 and ah.updates == 1 then return end", ""),
    ("auctions not per house", "Core.lua", "rec.auctions[h] = { at = Now(), rows = rows }", "rec.auctions = { [117] = { at = Now(), rows = rows } }"),
    ("orrery tags row bypasses the slash path", "Core.lua", 'set = function(v) Do("tags", v and "on" or "off") end', "set = function(v) ns.db.tags = v end"),
    ("orrery session row bypasses the slash path", "Core.lua", 'run = function() Do("newsession") end', "run = function() end"),
    ("polestar answer not required to be true", "Polestar.lua", "return ok and r == true", "return ok and r"),
    ("polestar version ignored", "Polestar.lua", "or api.version ~= 1 then return nil end", "then return nil end"),
    ("polestar errors not caught", "Polestar.lua", "local ok, r = pcall(api.IsItemNeeded, id)", "local ok, r = true, api.IsItemNeeded(id)"),
    ("polestar keep loses to triage order", "Inventory.lua", 'if r.polestar then return { kind = "keep", why = "polestar", value = 0 } end', ""),
    ("quest log event ignored", "Core.lua", "if ns.Polestar and ns.Polestar.Available() then QueueUpdate() end", ""),
    ("updates not coalesced", "Core.lua", "  if updatePending then return end\n", ""),
    ("forget yourself", "Core.lua", "if key == ns.me then return Say(L[\"that is the character you are playing\"]) end", ""),
    ("no key, no storage", "Core.lua", "  if not name or name == \"\" then return nil end\n", "  if not name then name = \"?\" end\n"),
]


def run(tests, mutant=None):
    global boot
    real = boot
    if mutant:
        def boot(*a, **k):  # noqa: F811
            return real(*a, **{**k, "mutant": mutant})
    try:
        for t in tests:
            t()
    finally:
        boot = real


def mutation_suite():
    killed, survived = [], []
    for m in MUTANTS:
        try:
            run(TESTS, m)
        except AssertionError as e:
            if "mutant anchor" in str(e):
                raise
            killed.append(m[0])
            continue
        except Exception:  # Lua errors count as a kill too
            killed.append(m[0])
            continue
        survived.append(m[0])
    print(f"mutants: {len(killed)} killed, {len(survived)} survived")
    assert not survived, f"surviving mutants: {survived}"


def main():
    run(TESTS)
    test_generated_values_smoke()
    mutation_suite()
    print("Appraiser harness: OK")


if __name__ == "__main__":
    main()
