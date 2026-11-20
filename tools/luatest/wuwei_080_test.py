"""Wuwei 0.8.0 harness: vendor flips (D-061), Athanor shopping list (D-062), best-exit line (D-063), when to post (D-064).

  uv run --no-project --with lupa python tools/luatest/wuwei_080_test.py
Reuses the steals harness (AH mocks, sell frames, fake browse backend) and adds a fake merchant (C_MerchantFrame,
GetMerchantNumItems/ItemID, UnitGUID/UnitName with optional secrets), an AthanorDB fixture, a Uses/Prices fixture and a
post-hours block. Synthetic data only. Secrets are `newproxy` objects whose every metamethod errors and whose type()
reports a string or number (P-017), so a guard that inspects one before testing for a secret fails here as in game.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_steals_test as st  # noqa: E402

strip, out, no_forbidden = st.strip, st.out, st.no_forbidden
ROOT = st.ROOT

# Loaded before the addon, so the addon's file-top `local type = type` captures the secret-aware type().
SECRETS = r"""
SECRET_S = newproxy(true); SECRET_N = newproxy(true)
for _, s in ipairs({ SECRET_S, SECRET_N }) do
  local mt = getmetatable(s)
  local function boom() error("attempt to use a secret value", 2) end
  for _, k in ipairs({ "__index", "__newindex", "__concat", "__len", "__lt", "__le", "__call", "__unm", "__add", "__sub",
                       "__mul", "__div", "__mod", "__pow", "__tostring" }) do mt[k] = boom end
end
local rawtype = type
function type(v) if rawequal(v, SECRET_S) then return "string" end if rawequal(v, SECRET_N) then return "number" end return rawtype(v) end
function issecretvalue(v) return rawequal(v, SECRET_S) or rawequal(v, SECRET_N) end
"""

MERCHANT = r"""

-- MERCH[i] = { id, info }; info as C_MerchantFrame.GetItemInfo returns it (MerchantItemInfo)
MERCH = {}
merchantCalls = {}
function GetMerchantNumItems() return #MERCH end
function GetMerchantItemID(i) return MERCH[i] and MERCH[i].id end
C_MerchantFrame = { GetItemInfo = function(i) return MERCH[i] and MERCH[i].info end }
for _, n in ipairs({ "BuyMerchantItem", "PickupMerchantItem", "BuybackItem", "RepairAllItems" }) do
  _G[n] = function() merchantCalls[#merchantCalls+1] = n end
end
npcGUID = "Creature-0-1465-0-2105-12345-000043F59F"; npcName = "Vendor Bob"
function UnitGUID(u) if u == "npc" then return npcGUID end end
playerName = "Mira"
function UnitName(u) if u == "npc" then return npcName end if u == "player" then return playerName end end
function GetNormalizedRealmName() return "Testrealm" end
nowT = nil
function mkMerchant() local f = CreateFrame("Frame", "MerchantFrame"); f.shown = true; return f end
NAMES[5001] = "Recipe: Vendor Thing"; NAMES[5002] = "Recipe: Thin Thing"; NAMES[5003] = "Bronze Gizmo"
NAMES[5004] = "Small Margin"; NAMES[5005] = "Dear Thing"; NAMES[5006] = "Token Thing"; NAMES[5008] = "Stacked Vial"
SELL[5001] = 1250; SELL[5002] = 500
for id = 5003, 5016 do SELL[id] = 10 end
SELL[5015] = nil                                    -- not cached yet: the vendor check waits for it (D-061)
local T = {}
function merchantItem(id, price, stack, avail, extra)
  local info = { name = NAMES[id], texture = 1, price = price, stackCount = stack or 1, numAvailable = avail,
                 isPurchasable = true, isUsable = true, hasExtendedCost = false }
  for k, v in pairs(extra or {}) do info[k] = v end
  MERCH[#MERCH+1] = { id = id, info = info }
end
"""

PLAN = r"""{ generated = "2026-11-09T07:00:00Z", houses = { [114] = "Horde", [117] = "Blackwater" }, items = {},
  steals = { generated = "2026-11-09T07:00:00Z", house = 114, items = {
    [13518] = { fair = 300000, buyMax = 150000, n = 5, kind = "recipe", classID = 9, subclassID = 2 } } },
  valuesByHouse = {
    [114] = { [5001] = "60000,6,s,50", [5005] = "120000,20,s,500", [5006] = "900000,20,s,500", [5014] = "31000,5,s,120",
              [5015] = "50000,10,s,300", [5016] = "50000,10,s,300" },
    [117] = { [5002] = "40000,0,l,0", [5001] = "garbage", [5003] = "0,0,s,0", [5014] = "200000,0,l,0" },
  },
  marketsByHouse = { [114] = { generated = "x", at = "2026-11-09T06:00:00Z", sectors = {
    { key = "herb", name = "Herbs", n = 2, chg24 = 4.2, chg7 = -8.1, up = 1, down = 1, items = {} },
    { key = "cloth", name = "Cloth", n = 2, chg24 = -1.5, chg7 = 2, up = 0, down = 1, items = {} } } } },
  -- Invented profiles (not from any generated file): herb peaks 06Z, recipe has no stability figure.
  postHoursByHouse = { [114] = { generated = "x", days = 9, from = "2026-12-01", to = "2026-12-09", window = 3, sectors = {
    herb = { best = 6, lift = 1.44, low = 17, lowLift = 0.58, n = 4321, days = 9, stab = 0.81, name = "Herbs",
             cls = { 7 }, subs = { 9 },
             prof = "90,95,100,105,110,120,150,130,140,110,100,95,90,85,80,70,60,55,60,70,80,90,95,100" },
    recipe = { best = 18, lift = 1.15, low = 5, lowLift = 0.8, n = 777, days = 9, name = "Recipes", cls = { 9 } },
    all = { best = 20, lift = 1.25, low = 8, lowLift = 0.75, n = 12345, days = 9, stab = 0.88, name = "All items" },
  } } },
}"""

PRICES = r"""{ generated = "x", window = 7, houses = { 114, 117 },
  snap = { [114] = "2026-11-09T07:00:00Z", [117] = "2026-11-09T06:00:00Z" }, sales = {}, items = {
  [2589] = "15,24,9000,6000,17,300,500,-4,2;19,26,3000,2000,21,80,150,-2,7",
  [5003] = "1900,2000,40,10,2000,40,50,0,7;",
  [5004] = "380,400,10,5,400,10,50,0,7;",
  [5008] = "700,720,90,50,700,30,40,0,7;",
  [5010] = "500,600,5,1,900,2,10,0,7;",
  [5012] = "300,2000,900,800,2000,40,50,0,7;",
  [5013] = "800,2000,900,800,2000,40,50,0,7;",
  [5001] = "70000,80000,2,1,90000,1,1,0,7;",
  [7005] = ";2000,2100,40,20,2100,30,50,0,7",
} }"""


def boot(plan=PLAN):
    rt, ns = st.p1.boot(extra=st.p2.EXTRA + st.STEALS_EXTRA + SECRETS)   # st.boot, with the secret mock loaded first
    g = rt.globals()
    ns.PLAN = rt.eval(plan)
    g.mkAH4()
    g.fire("AUCTION_HOUSE_SHOW")
    rt.execute(MERCHANT)
    ns.PRICES = rt.eval(PRICES)
    g.mkMerchant()
    g.server = 1794210120  # 07:42 UTC
    return rt, ns, g


def merch(rt, g, *items):
    g.MERCH = rt.table()
    for it in items:
        g.merchantItem(*it[:4], rt.table_from(it[4]) if len(it) > 4 else None)


def flips(ns):
    return [int(r.id) for r in ns.Vendor.flips.values()]


def vrows(ns):
    f = ns.Vendor.frame
    return [(strip(f.rows[i].signal.text), strip(f.rows[i].name.text), strip(f.rows[i].rule.text), strip(f.rows[i].gain.text))
            for i in range(1, ns.Vendor.MAX_ROWS + 1) if f.rows[i].shown]


STANDARD = [(5001, 5000, 1, 1), (5002, 10000, 1, 0), (5003, 500, 1, -1), (5004, 100, 1, -1), (5005, 100000, 1, -1),
            (5006, 1, 1, -1, {"hasExtendedCost": True}), (5008, 2000, 5, -1), (5009, 300, 1, 3)]


def test_vendor_flips_d061():
    rt, ns, g = boot()
    merch(rt, g, *STANDARD)
    before = len(g.printed)
    g.fire("MERCHANT_SHOW")
    # 5001 limited, Horde fair 6g: 6g x 0.95 - 24 h deposit (12s50c x 2.5% x 24 = 7s50c) - 50s = +5g 12s 50c
    # 5002 sold out, Blackwater asking-price fair 4g: 4g x 0.85 - 15s (5s x 12.5% x 24) - 1g = +2g 25s
    # 5003 unlimited, Horde sales 20s but 40 listed from 19s: capped at the floor: 19s x 0.95 - 1s - 5s = +12s 5c;
    # 5008 stack of 5 at 4s each: 7s x 0.95 - 1s/5 = 6s 45c - 4s = 2s 45c per unit, 12s 25c per purchase
    # 5004 +1s 61c on 1s (161% but < 10s), 5005 +1g 39s on 10g (< 20%), 5006 token cost, 5009 no value: none of them
    assert flips(ns) == [5001, 5002, 5008, 5003], flips(ns)       # limited first, then per purchase
    v = {int(r.id): r.verdict for r in ns.Vendor.flips.values()}
    assert v[5001].house == 114 and round(v[5001].margin) == 51250 and v[5001].label == "low" and v[5001].conf == 34
    assert v[5002].house == 117 and v[5002].basis == "listings" and round(v[5002].margin) == 22500 and v[5002].conf == 20
    assert round(v[5008].rowMargin) == 1225 and v[5008].conf == 50                  # 90 listed, 4/day: depth 0.5
    assert v[5003].capped and v[5003].rawFair == 2000 and round(v[5003].margin) == 1205 and v[5003].conf == 70
    # Values: a malformed or zero pipeline value is no value; Prices needs MIN_N sales
    V = ns.Vendor.Value
    assert V(5001, 117) is None and V(5003, 117) is None and V(5010, 114) is None
    assert V(5001, 114).src == "values" and V(5003, 114).src == "prices" and V(5003, 114).n == 40
    chat = out(g, before)
    assert chat.count("FLIP [") == 3, chat                                         # 5002 (20%) is under the alert floor
    assert ("FLIP [Recipe: Vendor Thing] 50s here · stock 1 · Horde ~6g → +5g 13s/u after cut and deposit · "
            "confidence 34% (low) · data 42m old · remembered (/wuwei vendors)") in chat, chat
    assert "Thin Thing" not in chat and "1 more possible flips with low confidence: see the vendor list" in chat
    assert "FLIP [Bronze Gizmo] 5s here · Horde ~19s → +12s 5c/u" in chat and "capped at today's floor · data 42m old" in chat
    assert "FLIP [Stacked Vial] 4s here (x5)" in chat
    # Panel beside the merchant window: limited first, then by margin per purchase
    f = ns.Vendor.frame
    assert f.shown and f.points[1][2].name == "MerchantFrame"
    assert "data 42m old" in strip(f.header.text)                                  # the oldest data behind a row
    rows = vrows(ns)
    assert [r[0] for r in rows] == ["LIMITED 1", "SOLD OUT", "FLIP", "FLIP"], rows
    assert rows[0][1] == "Recipe: Vendor Thing" and rows[0][2].startswith("50s → Horde ~6g · conf ") and rows[0][3] == "+5g 13s"
    assert "(asking)" in rows[1][2] and "(floor)" in rows[3][2]
    # Memory: limited flips only (sold out included), keyed by npc ID
    mem = g.WuweiDB.vendorStock["npc:12345"]
    assert mem.name == "Vendor Bob" and mem.zone == "Orgrimmar"
    assert mem["items"][5001].stock == 1 and mem["items"][5002].stock == 0 and mem["items"][5003] is None
    # Buying the recipe (stock 1 -> 0): MERCHANT_UPDATE repaints and updates memory, no second alert
    g.MERCH[1].info.numAvailable = 0
    before = len(g.printed)
    g.fire("MERCHANT_UPDATE")
    assert out(g, before) == "" and mem["items"][5001].stock == 0
    assert vrows(ns)[0][0] == "SOLD OUT"
    # Closing hides; a new visit alerts again
    g.fire("MERCHANT_CLOSED")
    assert not f.shown and flips(ns) == []
    before = len(g.printed); g.fire("MERCHANT_SHOW"); assert out(g, before).count("FLIP [") == 3
    # /wuwei vendors, the tooltip line, clear
    before = len(g.printed); g.SlashCmdList["WUWEI"]("vendors")
    txt = out(g, before)
    assert "[Recipe: Vendor Thing] at Vendor Bob (Orgrimmar): 50s · sold out, seen 0m ago · Horde ~6g (+5g 13s)" in txt, txt
    assert "Bronze Gizmo" not in txt
    line = strip(ns.Vendor.TooltipLine(5002))
    assert line == "Vendor stock: Vendor Bob (Orgrimmar) 1g · sold out, 0m ago", line
    g.server += 7200
    assert "2h ago" in strip(ns.Vendor.TooltipLine(5002))
    assert ns.Vendor.TooltipLine(5003) is None
    rows = [strip(r[1]) for r in ns.Tooltip.PriceRows(5002, None).values()]
    assert rows[-1].startswith("Vendor stock: Vendor Bob"), rows
    # /wuwei prices off hides the price block, not the vendor memory
    g.SlashCmdList["WUWEI"]("prices off")
    rows = [strip(r[1]) for r in ns.Tooltip.PriceRows(5002, None).values()]
    assert len(rows) == 1 and rows[0].startswith("Vendor stock: Vendor Bob"), rows
    assert ns.Tooltip.PriceRows(5003, None) is None
    g.SlashCmdList["WUWEI"]("prices full")
    g.SlashCmdList["WUWEI"]("vendors clear")
    assert ns.Vendor.TooltipLine(5002) is None
    # Off: no alerts, no panel; on again
    g.SlashCmdList["WUWEI"]("vendor off")
    before = len(g.printed); g.fire("MERCHANT_SHOW"); assert "FLIP" not in out(g, before) and not f.shown
    g.SlashCmdList["WUWEI"]("vendor on")
    # Never buys
    assert len(g.merchantCalls) == 0
    no_forbidden(g)


def test_limited_in_stock_alerts_under_the_confidence_floor():
    rt, ns, g = boot()
    merch(rt, g, *STANDARD)
    ns.Vendor.MIN_ALERT_CONF = 60  # 5001 (limited, in stock) is at 34%: it still alerts; 5008 (50%, unlimited) doesn't
    before = len(g.printed)
    g.fire("MERCHANT_SHOW")
    chat = out(g, before)
    assert "FLIP [Recipe: Vendor Thing]" in chat and "FLIP [Bronze Gizmo]" in chat, chat
    assert "FLIP [Stacked Vial]" not in chat and "Thin Thing" not in chat  # sold-out limited stays quiet


def test_vendor_floor_basis_pending_locked_memory_d061():
    rt, ns, g = boot()
    J = ns.Vendor.Judge
    # Review example: vendor 5s, sales 20s, but 900 listed from 3s: the AH undercuts the vendor, no verdict
    r, why = J(5012, 500, 1, 10)
    assert r is None and why == "floor"
    # 900 listed from 8s: the value is the floor, not the 20s median: 8s x 0.95 - 1s - 5s = +1s 60c, not worth it
    r = J(5013, 500, 1, 10)
    assert r.capped and r.fair == 800 and round(r.margin) == 160 and not r.worth and r.conf == 50
    assert J(5009, 300, 1, 10) == (None, "none")
    # Sales at Horde, asking prices at Blackwater: the sales verdict wins although the asking price promises more
    r = J(5014, 10000, 1, 10)
    assert r.house == 114 and r.basis == "sales" and round(r.margin) == 19350, (r.house, r.basis)
    ns.PLAN.valuesByHouse[114][5014] = None                       # no sales anywhere: the asking price may stand
    r = J(5014, 10000, 1, 10)
    assert r.house == 117 and r.basis == "listings"
    # Unknown vendor sell price: no verdict yet, the item data is requested, and its arrival re-judges (Scan)
    merch(rt, g, (5015, 5000, 1, -1), (5016, 5000, 1, 2, {"isPurchasable": False}), (5001, 5000, 1, 1))
    before = len(g.printed)
    g.fire("MERCHANT_SHOW")
    assert 5015 not in flips(ns) and 5015 in list(g.loadReq.values()), list(g.loadReq.values())
    # Can't buy it now (isPurchasable false): listed last as CAN'T BUY, no chat, not remembered
    assert flips(ns) == [5001, 5016], flips(ns)
    assert vrows(ns)[-1][0] == "CAN'T BUY" and "5016" not in out(g, before), out(g, before)
    assert g.WuweiDB.vendorStock["npc:12345"]["items"][5016] is None
    g.SELL[5015] = 10
    before = len(g.printed)
    g.fire("ITEM_DATA_LOAD_RESULT", 5015, True)
    assert 5015 in flips(ns) and "FLIP [" in out(g, before), out(g, before)
    # A secret isPurchasable reads as buyable (not inspected)
    g.MERCH[2].info.isPurchasable = g.SECRET_N
    g.fire("MERCHANT_UPDATE")
    assert ns.Vendor.lastError is None and g.WuweiDB.vendorStock["npc:12345"]["items"][5016].stock == 2
    # The memory follows what the vendor shows: no longer worth it -> forgotten; now unlimited -> forgotten
    ns.PLAN.valuesByHouse[114][5016] = "6000,10,s,300"
    g.fire("MERCHANT_UPDATE")
    assert g.WuweiDB.vendorStock["npc:12345"]["items"][5016] is None
    g.MERCH[3].info.numAvailable = -1
    g.fire("MERCHANT_UPDATE")
    assert g.WuweiDB.vendorStock["npc:12345"] is None                         # last item gone: the vendor entry too
    # A secret itemID in ITEM_DATA_LOAD_RESULT is dropped before it is used as a table key (an error in game)
    g.WUWEI_NS = ns
    rt.execute("""setmetatable(WUWEI_NS.Vendor.pendingSell, { __index = function(_, k)
      if issecretvalue(k) then error("secret used as a table key") end end })""")
    g.fire("ITEM_DATA_LOAD_RESULT", g.SECRET_N, True)
    # Not at a merchant: a late item-data event doesn't scan
    g.fire("MERCHANT_CLOSED")
    ns.Vendor.pendingSell[5015] = True
    g.fire("ITEM_DATA_LOAD_RESULT", 5015, True)
    assert flips(ns) == []
    # Garbage memory survives pruning; a scan error shows in /wuwei status
    rt.execute("WuweiDB.vendorStock = { junk = 5, bad = { items = 3 }, empty = { items = {} } }")
    ns.Vendor.MAX_MEMORY = 0
    g.MERCH[3].info.numAvailable = 1                              # a limited flip again: Remember -> Prune runs
    g.fire("MERCHANT_SHOW")
    assert ns.Vendor.lastError is None, ns.Vendor.lastError
    assert sorted(g.WuweiDB.vendorStock.keys()) == [], list(g.WuweiDB.vendorStock.keys())
    ns.Vendor.lastError = "boom"
    before = len(g.printed); g.SlashCmdList["WUWEI"]("status")
    assert "vendor check error: boom" in out(g, before)
    no_forbidden(g)


def test_vendor_secrets_and_garbage_d061():
    rt, ns, g = boot()
    # Secret npc identity: no memory key, but flips still judged and alerted; no error
    g.npcGUID = g.SECRET_S; g.npcName = g.SECRET_S
    merch(rt, g, (5001, 5000, 1, 1), (5003, 500, 1, -1))
    g.MERCH[2].info.numAvailable = g.SECRET_N             # a secret stock reads as unlimited
    g.MERCH[2].info.hasExtendedCost = g.SECRET_N          # a secret flag: skipped, never inspected
    before = len(g.printed)
    g.fire("MERCHANT_SHOW")
    assert ns.Vendor.lastError is None, ns.Vendor.lastError
    assert flips(ns) == [5001] and "FLIP [Recipe: Vendor Thing]" in out(g, before)
    assert g.WuweiDB.vendorStock is None or len(list(g.WuweiDB.vendorStock.keys())) == 0
    # Name only (GUID secret): keyed by name
    g.npcName = "Vendor Bob"
    g.fire("MERCHANT_CLOSED"); g.fire("MERCHANT_SHOW")
    assert g.WuweiDB.vendorStock["name:Vendor Bob"]["items"][5001].stock == 1
    # Garbage merchant data: non-table info, missing IDs, zero prices, a secret price
    merch(rt, g, (5001, 0, 1, 1), (5003, 500, 1, -1))
    g.MERCH[2].info.price = g.SECRET_N
    rt.execute("MERCH[3] = { id = nil, info = { price = 5 } }; MERCH[4] = { id = 5004, info = 'junk' }")
    g.fire("MERCHANT_UPDATE")
    assert ns.Vendor.lastError is None and flips(ns) == []
    # No merchant API at all (feature detection)
    rt.execute("C_MerchantFrame = nil; GetMerchantNumItems = nil")
    g.fire("MERCHANT_UPDATE")
    assert ns.Vendor.lastError is None and flips(ns) == []


def test_vendor_static_never_buys():
    src = (ROOT / "Vendor.lua").read_text()
    for name in ("BuyMerchantItem", "PickupMerchantItem", "BuybackItem", "SetScript(\"OnClick\""):
        assert name not in src, name
    # Every merchant-info field is read through Num/Str, or copied raw and tested with Secret before any comparison (P-017)
    for m in re.finditer(r"info\.(\w+)", src):
        line = src[src.rfind("\n", 0, m.start()) + 1: src.find("\n", m.start())]
        assert ("Num(info." in line or "Str(info." in line or "ext, cur = info.hasExtendedCost" in line
                or "local buy = info.isPurchasable" in line), line
    for raw, cmp in (("ext", "ext ~= true"), ("cur", "cur == nil"), ("buy", "buy == false")):
        lines = [ln for ln in src.splitlines() if cmp in ln]
        assert lines, cmp
        for ln in lines:
            assert f"Secret({raw})" in ln and ln.index(f"Secret({raw})") < ln.index(cmp), ln


ATHANOR = r"""AthanorDB = { shopping = { at = server - 7200, prof = 333, name = "Enchanting|cffff0000X",
  items = {
    { id = 2589, qty = 20, house = 114, src = "ah" },
    { id = 10940, qty = 4.2, house = 114, src = "de", via = 12784 },
    { id = 2589, qty = 5, src = "ah" },
    { id = 4304, qty = 3, house = 117, src = "ah" },
    { id = 3371, qty = 10, src = "vendor" },
    { id = "bad" }, "junk",
    { id = 8153, src = "de" },
    { id = 3357, qty = -3, src = "weird" },
  } } }
NAMES[10940] = "Strange Dust"
"""


def shop_rows(ns, house=114):
    return [(strip(r.signal), strip(r.name or ""), strip(r.rule)) for r in ns.Shop.Rows(house, 20).values()]


def test_shop_tab_d062():
    rt, ns, g = boot()
    S = ns.Shop
    # Missing or malformed AthanorDB: no rows, a status line, no error
    for setup in ("AthanorDB = nil", "AthanorDB = 5", "AthanorDB = { shopping = 'x' }",
                  "AthanorDB = { shopping = { items = 'y', at = 'z' } }", "AthanorDB = { shopping = { items = { 1, 2 } } }"):
        rt.execute(setup)
        assert len(list(ns.Shop.Rows(114, 20).values())) == 0, setup
        S.StatusText(114)
    rt.execute("AthanorDB = nil")
    assert "no Athanor shopping list" in S.StatusText(114)
    rt.execute(ATHANOR)
    rows = shop_rows(ns)
    # 2589 merged (114 + any house), the DE fodder by `via`, a bad qty reads x?, the "de" line without fodder is skipped
    assert [r[0] for r in rows] == ["BUY", "DE", "BUY"], rows
    assert rows[0][2].startswith("x25 · ~3s 75c at the floor"), rows[0]       # Linen Cloth floor 15c x 25
    assert rows[1][2] == "x5 · DE → Strange Dust", rows[1]
    assert rows[2][2] == "x?", rows[2]
    assert [int(r.id) for r in ns.Shop.Rows(114, 20).values()] == [2589, 12784, 3357]
    st_ = S.StatusText(114)
    assert "Shop: Athanor list for Enchanting||cffff0000X · 3 to buy here · 1 at the other house · 1 from vendors · list 2h old" == st_, st_
    assert "3 to buy here · +1 more · 1 at the other house" in S.StatusText(114, None, 2)   # past the panel's rows
    # At Blackwater: the 117 item and the any-house line
    assert [int(r.id) for r in ns.Shop.Rows(117, 20).values()] == [2589, 4304, 3357]
    # Panel tab: rows, Search cancels a running steals scan before the search goes out (D-057)
    P, f, ah = ns.Panel, ns.Panel.frame, g.AuctionHouseFrame
    g.WUWEI_NS = ns
    rt.execute("""function AuctionHouseFrame:QueryItem(ctx, key)
      self.queried[#self.queried+1] = { ctx = ctx, key = key, scanning = WUWEI_NS.Steals.state.active } end""")
    ns.Steals.hooked = None
    g.fire("AUCTION_HOUSE_SHOW")
    g.respond = "defer"
    assert ns.Steals.Scan() is True and ns.Steals.state.active
    P.SetMode("shop")
    assert P.Mode() == "shop" and strip(f.tabs[4].label) == "[Shop]"
    P.Refresh()
    assert strip(f.rows[1].name.text) == "Linen Cloth" and f.rows[1].button.shown and not f.rows[4].shown
    assert strip(f.steals.text).startswith("Shop: Athanor list")
    f.rows[2].button.scripts.OnClick(f.rows[2].button)
    q = ah.queried[len(ah.queried)]
    assert q.key.itemID == 12784 and q.scanning is False and not ns.Steals.state.active
    # Empty list for this house
    rt.execute("AthanorDB = { shopping = { at = server, items = { { id = 4304, qty = 1, house = 117 } } } }")
    P.Refresh()
    assert not f.rows[1].shown and "Nothing on the Athanor list to buy at Horde (114)" in strip(f.empty.text)
    rt.execute("AthanorDB = nil"); P.Refresh()
    assert "Open Athanor" in strip(f.empty.text)
    # char (Athanor, additive): only this character's list is shown; an alt's list says whose it is
    rt.execute(ATHANOR)
    g.AthanorDB.shopping.char = "Mira-Testrealm"
    assert S.CharKey() == "Mira-Testrealm" and len(list(S.Rows(114, 20).values())) == 3
    g.AthanorDB.shopping.char = "Alt|cff00ff00-Testrealm"
    assert len(list(S.Rows(114, 20).values())) == 0
    P.Refresh()
    assert not f.rows[1].shown and "is Alt||cff00ff00-Testrealm's" in f.empty.text, f.empty.text   # escaped, raw text
    assert f.steals.text == ("|cffa0a0a0Shop: the Athanor list is from Alt||cff00ff00-Testrealm (2h old); "
                             "open Athanor's panel on this character for yours.|r"), f.steals.text   # dimmed
    g.playerName = g.SECRET_S                                     # own name unreadable: shown, as before the field
    assert S.CharKey() is None and len(list(S.Rows(114, 20).values())) == 3
    g.playerName = "Mira"; g.AthanorDB.shopping.char = g.SECRET_S  # a secret char field is ignored
    assert len(list(S.Rows(114, 20).values())) == 3
    no_forbidden(g)


USES = r"""return function(ns) ns.USES = { generated = "x", houses = { 114, 117 }, items = {
  [7001] = "500|30000,52000|20000,25000|",
  [7002] = "800|4000,|,||x",
  [7003] = "20000|10000,|,|",
  [7004] = "300|,|,|",
  [7005] = "100|900,|,|",
} } end"""


def test_best_exit_line_d063():
    rt, ns, g = boot()
    rt.execute(USES)(ns)
    E = ns.Exits

    def best(id_, ranks=None):
        r = E.BestRow(id_, rt.table_from({"ranks": rt.table_from(ranks or {})}))
        return None if r is None else (strip(r[1]), strip(r[2]))
    # Blackwater nets more even after its 5x deposit: 5g20s - 15s; DE at the better house; vendor last
    assert best(7001) == ("Best", "sell at Blackwater ~5g 5s · DE ~2g 50s (no Enchanting) · vendor 5s"), best(7001)
    assert best(7001, {333: 120}) == ("Best", "sell at Blackwater ~5g 5s · DE ~2g 50s · vendor 5s")
    raw = E.BestRow(7001, rt.table_from({"ranks": rt.table_from({})}))[2]
    assert raw.startswith("|cff40e060sell at Blackwater")                     # the best exit is green
    assert best(7002) == ("Best", "sell at Horde ~35s 20c · vendor 8s · no DE (can't be disenchanted)"), best(7002)
    assert best(7003) == ("Best", "vendor 2g · sell at Horde: deposit eats it"), best(7003)
    assert best(7004) is None                                                 # vendor only: the Vendor row says it
    # A uses entry wins over the price table: no Blackwater exit for 7005 although Prices has one there
    assert best(7005) == ("Best", "sell at Horde ~8s 40c · vendor 1s"), best(7005)   # 9s - 1s x 2.5% x 24
    ns.USES = None
    assert best(7005) == ("Best", "sell at Blackwater ~17s 85c"), best(7005)  # Prices fallback: 21s x 0.85
    assert best(5010) is None                       # 2 sales and 5 listed: no AH value from the price table either
    no_forbidden(g)


def test_when_to_post_d064():
    rt, ns, g = boot()
    M = ns.Markets
    # No `date`: UTC
    rt.execute("date = nil")
    assert M.HoursShort(114, "herb") == "post 06-09 (9d)" and M.HoursShort(117, "herb") is None
    assert M.HoursShort(114, "recipe") == "post 18-21 (9d, noisy)"           # no stability figure = noisy
    # A client 5 hours behind UTC: local time; both clocks read from one timestamp
    rt.execute("""dateArgs = {}
      time = function() return server end
      date = function(f, t) dateArgs[#dateArgs+1] = t or "none"
        local h = math.floor(((t or server) % 86400) / 3600)
        if f == "!*t" then return { hour = h, min = 42 } end return { hour = (h - 5) % 24, min = 42 } end""")
    assert M.LocalOffset() == 19 * 60 and M.HoursShort(114, "herb") == "post 01-04 (9d)"
    assert set(g.dateArgs.values()) == {g.server} and len(g.dateArgs) == 4   # two calls, each reads time() once
    txt = M.HoursText(114, "herb")
    assert txt == "sales peak 01-04 local (×1.4), quiet 12-15 · now ×1.3 · 9 days", txt   # 07 UTC: index 130
    assert M.HoursText(114, "recipe").endswith("9 days · noisy")
    # Markets overview: sector rows carry the window; the status line says what it means
    P, f = ns.Panel, ns.Panel.frame
    P.SetMode("markets")
    P.Refresh()
    assert strip(f.rows[1].rule.text).endswith("· post 01-04 (9d)"), strip(f.rows[1].rule.text)
    assert "post" not in strip(f.rows[2].rule.text)                            # no cloth profile
    assert "post = the 3-hour sales peak (local time) over 9 days of sales" in strip(f.steals.text)
    f.rows[1].button.scripts.OnClick(f.rows[1].button)                        # open Herbs
    assert strip(f.steals.text).endswith("\nsales peak 01-04 local (×1.4), quiet 12-15 · now ×1.3 · 9 days")
    # A half-hour zone (UTC+5:30): minutes shown
    rt.execute("""date = function(f, t) if f == "!*t" then return { hour = 7, min = 42 } end return { hour = 13, min = 12 } end""")
    assert M.LocalOffset() == 330 and M.HoursShort(114, "herb") == "post 11:30-14:30 (9d)"
    rt.execute("""date = function(f, t) local h = math.floor(((t or server) % 86400) / 3600)
        if f == "!*t" then return { hour = h, min = 42 } end return { hour = (h - 5) % 24, min = 42 } end""")
    # Item -> group: sector by class and subclass, else class-only, else all
    rt.execute("""C_Item.GetItemInfoInstant = function(id)
      local c = ({ [2449] = {7, 9}, [13518] = {9, 2}, [2589] = {7, 5} })[id]
      if c then return id, "t", "s", "", 1, c[1], c[2] end end""")
    assert M.SectorFor(114, 2449) == "herb" and M.SectorFor(114, 13518) == "recipe" and M.SectorFor(114, 2589) == "all"
    assert M.SectorFor(114, 1) == "all" and M.SectorFor(117, 2449) is None
    # Post box: one grey line under the fees
    assert M.PostHint(114, 2449) == "When to post (Herbs): " + txt
    cf = g.AuctionHouseFrame.CommoditiesSellFrame
    cf.shown = True; cf.item = g.mkLoc(2449); cf.dur = 1; cf.qty = 20; cf.price = 30
    cf.UpdatePostState(cf)
    box = strip(g.WuweiPostFrame.text.text)
    assert box.endswith("When to post (Herbs): " + txt), box
    cf.item = g.mkLoc(2589); cf.UpdatePostState(cf)
    assert "When to post (All items)" in strip(g.WuweiPostFrame.text.text)
    # A plan without the block: no line, no error
    ns.PLAN.postHoursByHouse = None
    cf.UpdatePostState(cf)
    assert "When to post" not in strip(g.WuweiPostFrame.text.text)
    no_forbidden(g)


def check_generated():
    """The private generated data, when present: every value and post-hours block decodes, and best-exit rows render."""
    if not (ROOT / "Data" / "Plan.lua").exists():
        return "generated: no Data/Plan.lua (skipped)"
    rt, ns = st.p1.boot(use_generated_plan=True, use_generated_prices=True)
    p = ns.PLAN
    nv = 0
    for h in (114, 117):
        vb = p.valuesByHouse and p.valuesByHouse[h]
        for i in (list(vb.keys()) if vb else []):
            v = ns.Vendor.Value(int(i), h)
            assert v and v.fair > 0 and v.basis in ("sales", "listings"), (h, i)
            nv += 1
        hd = ns.Markets.HoursData(h)
        for key in (list(hd.sectors.keys()) if hd else []):
            assert ns.Markets.HoursText(h, key), (h, key)
    nb = 0
    for i in list(ns.USES["items"].keys())[:2000]:
        if ns.Exits.BestRow(int(i), rt.table_from({"ranks": rt.table_from({})})):
            nb += 1
    return f"generated: {nv} vendor values, best-exit rows for {nb} of the first 2000 uses items"


def main():
    for t in (test_vendor_flips_d061, test_limited_in_stock_alerts_under_the_confidence_floor, test_vendor_floor_basis_pending_locked_memory_d061, test_vendor_secrets_and_garbage_d061,
              test_vendor_static_never_buys, test_shop_tab_d062,
              test_best_exit_line_d063, test_when_to_post_d064):
        t()
        print("ok", t.__name__)
    print("Wuwei 0.8.0 harness: OK")
    print(check_generated())


if __name__ == "__main__":
    main()
