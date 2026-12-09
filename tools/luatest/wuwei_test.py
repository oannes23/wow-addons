"""Offline harness for addons/Wuwei: runs the addon in Lua 5.1 (lupa) against mocked WoW APIs and frames.

  uv run --no-project --with lupa python tools/luatest/wuwei_test.py
Covers: tooltip text, row ordering, house selection, search throttle, empty-house behaviour, AH show/hide.
"""
import re
from pathlib import Path

import lupa.lua51 as lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Wuwei"

MOCK = r"""
now = 0; server = 1794210120; printed = {}; zone, subzone, faction, mapID = "Orgrimmar", "", "Horde", 85
function print(...) local t = {} for i = 1, select('#', ...) do t[#t+1] = tostring(select(i, ...)) end printed[#printed+1] = table.concat(t, " ") end
function GetTime() return now end
function GetServerTime() return server end   -- 2026-11-09T07:42:00Z, i.e. plan age 42m
function GetZoneText() return zone end
function GetSubZoneText() return subzone end
function UnitFactionGroup() return faction end
function UnitGUID(u) return "Player-1-00000001" end -- D-083: owned/mail state is per character
C_Map = { GetBestMapForUnit = function() return mapID end, GetMapInfo = function(id) return { name = "Map" .. id } end }
EventUtil = { ContinueOnAddOnLoaded = function(_, fn) fn() end }
SlashCmdList = {}
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
Enum = { TooltipDataType = { Item = 0 } }
postCalls = {}
TooltipDataProcessor = { AddTooltipPostCall = function(t, fn) postCalls[#postCalls+1] = { t, fn } end }

-- Frames: records text, shown state, anchors, scripts.
frames = {}
local function newFS() local f = { text = "" } function f:SetText(t) self.text = t end function f:SetPoint() end
  function f:SetWidth() end function f:SetJustifyH() end return f end
local FRAME = {}
function FRAME:RegisterEvent(e) self.ev[e] = true end
function FRAME:SetScript(n, fn) self.scripts[n] = fn end
function FRAME:Show() self.shown = true end
function FRAME:Hide() self.shown = false end
function FRAME:IsShown() return self.shown end
function FRAME:SetSize() end function FRAME:SetFrameStrata() end
function FRAME:SetAllPoints() end function FRAME:SetColorTexture() end function FRAME:ClearAllPoints() self.points = {} end
function FRAME:SetPoint(...) self.points = self.points or {} self.points[#self.points+1] = { ... } end
-- Widget methods the carry list window (D-082) calls; plain state holders.
for _, n in ipairs({ "SetMovable", "SetClampedToScreen", "EnableMouse", "EnableMouseWheel", "RegisterForDrag", "SetAutoFocus",
  "SetMaxLetters", "SetMinMaxValues", "SetStatusBarTexture", "ClearFocus", "StartMoving", "StopMovingOrSizing", "SetTexture" }) do FRAME[n] = function() end end
function FRAME:SetValue(v) self.value = v end
function FRAME:SetStatusBarColor(r, g, b) self.color = { r, g, b } end
function FRAME:GetText() return self.text or "" end
function FRAME:SetText(t) self.label = t self.text = t end
function FRAME:CreateFontString() return newFS() end
function FRAME:CreateTexture() return setmetatable({ ev = {}, scripts = {} }, { __index = FRAME }) end
function CreateFrame(kind, name, parent)
  local f = setmetatable({ ev = {}, scripts = {}, shown = false, kind = kind, name = name }, { __index = FRAME })
  frames[#frames+1] = f
  if name then _G[name] = f end
  return f
end
function fire(e, ...) for _, f in ipairs(frames) do if f.ev[e] and f.scripts.OnEvent then f.scripts.OnEvent(f, e, ...) end end end

-- Fake Blizzard AH frame.
AuctionHouseSearchContext = { BuyItems = 20, BuyCommodities = 21 }
sent = {}; selected = {}; browse = {}
function mkAH()
  local ah = CreateFrame("Frame", "AuctionHouseFrame")
  function ah:QueryItem(ctx, key) sent[#sent+1] = { ctx = ctx, id = key.itemID } end
  function ah:SelectBrowseResult(r) selected[#selected+1] = r end
  function ah:SendBrowseQuery(s) browse[#browse+1] = s end
  function ah:SetSearchText() end
  return ah
end
commodity = true
C_AuctionHouse = {
  MakeItemKey = function(id) return { itemID = id } end,
  GetItemKeyInfo = function(key) return commodity and { isCommodity = true } or nil end,
}
NAMES = { [4304] = "Thick Leather", [4338] = "Mageweave Cloth", [3357] = "Liferoot", [2772] = "Iron Ore", [8153] = "Wildvine", [2589] = "Linen Cloth",
          [13518] = "Recipe: Sample", [8485] = "Cat Carrier (Bombay)", [13335] = "Deathcharger's Reins", [12784] = "Arcanite Reaper" }  -- builtin steals sample
loadReq = {}
C_Item = { GetItemNameByID = function(id) return NAMES[id] end, RequestLoadItemDataByID = function(id) loadReq[#loadReq+1] = id end }
"""

TOC_LUA = ["Locales/enUS.lua", "Data/Builtin.lua", "Data/Plan.lua", "Data/Prices.lua", "Data/Carry.lua", "Data/Uses.lua", "Data/Snipes.lua", "Plan.lua", "Polestar.lua", "Role.lua", "House.lua", "Camp.lua", "Prices.lua", "Exits.lua", "UsedIn.lua", "Ledger.lua", "Mail.lua", "MailLog.lua", "MailHand.lua", "Post.lua", "Carry.lua", "CarryList.lua", "Wanted.lua", "Proposals.lua", "Repost.lua", "Sync.lua", "SnipeLog.lua", "Snipes.lua", "Tooltip.lua", "Markets.lua", "Shop.lua", "Vendor.lua", "MerchantLog.lua", "Inventory.lua", "Stock.lua", "Panel.lua", "Suggest.lua", "Steals.lua", "Keys.lua", "Sellers.lua", "Core.lua"]


def toc_files():
    toc = (ROOT / "Wuwei_Forever.toc").read_text().replace("\\", "/")
    return [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]


def strip_colors(s: str) -> str:
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", s)


GENERATED = ("Data/Plan.lua", "Data/Prices.lua", "Data/Uses.lua", "Data/Carry.lua", "Data/Snipes.lua")  # private pipeline output, gitignored; the client tolerates their absence


def boot(use_generated_plan: bool = False, extra: str = "", use_generated_prices: bool = False):
    """Load the addon in TOC order. The generated Data/Plan.lua and Data/Prices.lua (private, gitignored) are skipped
    unless asked for, so assertions run against Data/Builtin.lua regardless of what the pipeline last exported."""
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if extra:
        rt.execute(extra)
    ns = rt.table()
    files = toc_files()
    assert files == TOC_LUA, files  # TOC order is what we test
    for f in files:
        p = ROOT / f
        if (f == "Data/Plan.lua" and not use_generated_plan) or (f in ("Data/Prices.lua", "Data/Uses.lua") and not use_generated_prices) \
                or f in ("Data/Carry.lua", "Data/Snipes.lua"):  # the carry list (D-073) is per-plan private data; wuwei_carry_test fabricates one
            continue
        if not p.exists():
            assert f in GENERATED, f"missing {f}"
            continue
        chunk = rt.execute("return loadstring(...)", p.read_text(), "@" + f)
        assert chunk is not None, f"syntax error in {f}"
        chunk("Wuwei", ns)
    return rt, ns


def main() -> None:
    rt, ns = boot()
    g = rt.globals()
    det = lambda: tuple(ns.House.Detect())[0]

    # --- Core init / db
    assert g.WuweiDB.enabled is True and g.WuweiDB.house is None
    assert g.WuweiDB.shuttle is False                       # shuttle off by default (D-028); test_shuttle_off covers it
    g.WuweiDB.shuttle = True                                # the assertions below are the shuttle-on behaviour
    assert len(g.postCalls) == 1 and g.postCalls[1][1] == 0  # Item tooltip post-call registered

    # --- Plan helpers
    P = ns.Plan
    assert P.Money(0) == "0c" and P.Money(360) == "3s 60c" and P.Money(1300) == "13s" and P.Money(10002) == "1g 2c" and P.Money(10203) == "1g 2s 3c"
    assert P.AgeText() == "42m", P.AgeText()
    assert P.ParseTime("1970-01-02T00:00:00Z") == 86400 and P.ParseTime("2000-03-01T00:00:00Z") == 951868800

    # --- House selection: faction, zone (and subzone), map, override
    assert tuple(ns.House.Detect())[0] == 114                                    # Horde
    g.faction = "Alliance"; assert det() == 111                       # Alliance
    g.faction = "Horde"
    g.zone, g.subzone = "Stranglethorn Vale", "Booty Bay"; assert det() == 117   # subzone -> Blackwater
    g.zone, g.subzone = "Gadgetzan", ""; assert det() == 117
    g.zone, g.subzone = "Orgrimmar", ""
    ns.House.BLACKWATER_MAPS[999] = True; g.mapID = 999; assert det() == 117
    g.mapID = 85; assert det() == 114
    assert ns.House.Set("111") and det() == 111                       # manual override wins
    assert ns.House.Set("auto") and det() == 114
    assert not ns.House.Set("banana")
    g.faction = None; h, why, conf = ns.House.Detect(); assert h is None and "unknown" in why and conf is False
    g.faction = "Horde"
    h, why, conf = ns.House.Detect(); assert (h, conf) == (114, True)             # Orgrimmar: faction capital
    g.zone = "Ratchet"; h, why, conf = ns.House.Detect(); assert (h, conf) == (114, False)   # fallback outside a capital
    g.zone = "Orgrimmar"

    # --- Tooltip text (at Horde AH 114, plan 42m old)
    line = strip_colors(ns.Tooltip.Line(4304))
    assert line == "Wuwei: SHUTTLE → BW ≥ 13s · ref 6s · 42m", line
    assert strip_colors(ns.Tooltip.Line(4338)) == "Wuwei: SELL ≥ 4s 20c · ref 3s 60c · 42m"
    assert strip_colors(ns.Tooltip.Line(2589)) == "Wuwei: BUY ≤ 35c · ref 40c · 42m"
    assert strip_colors(ns.Tooltip.Line(2772)) == "Wuwei: HOLD ref 9s · 42m"
    assert ns.Tooltip.Line(12345) is None                                         # not in plan: no line
    g.zone = "Everlook"                                                           # at Blackwater: shuttle = sell side
    assert strip_colors(ns.Tooltip.Line(4304)) == "Wuwei: SHUTTLE sell ≥ 13s · ref 14s 50c · 42m"
    g.zone = "Orgrimmar"
    assert "|cffffa030" in ns.Tooltip.Line(4304)                                  # coloured by signal
    # Post-call wiring: adds exactly one line for plan items, none otherwise, none when disabled.
    tip = rt.eval("{ lines = {}, AddLine = function(self, t) self.lines[#self.lines+1] = t end }")
    post = g.postCalls[1][2]
    post(tip, rt.eval("{ id = 4304 }")); post(tip, rt.eval("{ id = 1 }")); post(tip, rt.eval("{}"))
    assert len(list(tip.lines.values())) == 1
    g.WuweiDB.enabled = False; post(tip, rt.eval("{ id = 4338 }")); assert len(list(tip.lines.values())) == 1
    g.WuweiDB.enabled = True

    # --- Row ordering by gain (desc), AVOID dropped, house filtering
    ids = [p.id for p in P.Plays(114).values()]
    assert ids == [3357, 4304, 8153, 4338, 2589, 2772], ids                       # gains 52,38,27,9,4,0
    assert [p.id for p in P.Plays(114, 3).values()] == [3357, 4304, 8153]
    assert P.Plays(111) and len(list(P.Plays(111).values())) == 0                 # no plan rows for Alliance

    # --- Panel: not shown until AUCTION_HOUSE_SHOW; anchors to AuctionHouseFrame; hides on close
    ah = g.mkAH(); ah.shown = True
    assert ns.Panel.frame is None
    g.WuweiDB.panelMode = "plays"                                            # Plays tab (D-058); steals is the default
    g.fire("AUCTION_HOUSE_SHOW")
    f = ns.Panel.frame
    assert f.shown and f.points[1][1] == "TOPLEFT" and f.points[1][2].name == "AuctionHouseFrame" and f.points[1][3] == "TOPRIGHT"
    head = strip_colors(f.header.text)
    assert head == "Horde AH (114) · data 42m old · SAMPLE DATA · market: DEFLATION", head
    texts = [(strip_colors(f.rows[i].name.text), strip_colors(f.rows[i].gain.text), strip_colors(f.rows[i].signal.text))
             for i in range(1, 16) if f.rows[i].shown]
    assert texts[0] == ("Liferoot", "+52g", "SHUTTLE") and texts[1][0] == "Thick Leather" and len(texts) == 6, texts
    assert not f.rows[7].shown
    g.fire("AUCTION_HOUSE_CLOSED"); assert not f.shown
    g.WuweiDB.enabled = False; g.fire("AUCTION_HOUSE_SHOW"); assert not f.shown; g.WuweiDB.enabled = True  # toggled off

    # --- Name fallback + async load refresh
    g.NAMES[3357] = None
    g.fire("AUCTION_HOUSE_SHOW")
    assert f.rows[1].name.text == "item:3357" and 3357 in list(g.loadReq.values())
    g.NAMES[3357] = "Liferoot"; g.fire("ITEM_DATA_LOAD_RESULT", 3357, True)
    assert f.rows[1].name.text == "Liferoot"

    # --- Graceful with no plays for a house (Alliance) and with an unknown house
    g.faction = "Alliance"; g.fire("AUCTION_HOUSE_SHOW")
    assert f.shown and not f.rows[1].shown and "No plays" in f.empty.text, f.empty.text
    g.faction = None; g.fire("AUCTION_HOUSE_SHOW")
    assert f.shown and "House unknown" in f.empty.text and "unknown AH" in f.header.text
    g.faction = "Horde"; g.fire("AUCTION_HOUSE_SHOW")
    # Empty plan items and a missing plan entirely must not error either.
    ns.PLAN = rt.eval('{ generated = "bad", items = {} }'); g.fire("AUCTION_HOUSE_SHOW")
    assert not f.rows[1].shown and "data age unknown" in f.header.text  # D-088: was "?"
    assert ns.Tooltip.Line(4304) is None
    ns.PLAN = None; ns.BUILTIN_PLAN = None; g.fire("AUCTION_HOUSE_SHOW"); assert not f.rows[1].shown
    ns.PLAN = None; rt.execute("return nil")

    # --- Search hand-off: QueryItem + SelectBrowseResult; item-info fallback to name search
    rt2, ns2 = boot(); g2 = rt2.globals()
    ah2 = g2.mkAH(); ah2.shown = True; g2.fire("AUCTION_HOUSE_SHOW")
    ok, how = ns2.Panel.Search(4304)
    assert ok and how == "itemkey" and g2.sent[1].ctx == 21 and g2.sent[1].id == 4304 and g2.selected[1].itemKey.itemID == 4304
    g2.commodity = False
    ok, how = ns2.Panel.Search(4304)
    assert ok and how == "name" and g2.browse[1] == "Thick Leather"
    ah2.shown = False
    ok, why = ns2.Panel.Search(4304); assert not ok and "not open" in why

    # --- Throttle: never more than 100 searches in any 60 s window; recovers afterwards
    rt3, ns3 = boot(); g3 = rt3.globals()
    ah3 = g3.mkAH(); ah3.shown = True; g3.fire("AUCTION_HOUSE_SHOW")
    done = 0
    for i in range(150):
        g3.now = i * 0.1                                  # 150 clicks inside 15 s
        ok, _ = ns3.Panel.Search(4304)
        done += 1 if ok else 0
    assert done <= 100 and len(list(g3.sent.values())) == done, done
    assert done == 90, done                               # margin below Blizzard's 100/min
    g3.now = 59.0; assert not ns3.Panel.Search(4304)[0]   # still inside the window of the first call
    g3.now = 60.5; assert ns3.Panel.Search(4304)[0]       # window slid; allowed again
    assert any("search limit" in p for p in g3.printed.values())

    # --- Slash commands
    rt4, ns4 = boot(); g4 = rt4.globals(); slash = g4.SlashCmdList["WUWEI"]
    slash("house 117"); assert g4.WuweiDB.house == 117
    slash("house auto"); assert g4.WuweiDB.house is None
    slash("toggle"); assert g4.WuweiDB.enabled is False
    slash("toggle"); assert g4.WuweiDB.enabled is True
    slash("status"); slash("probe"); slash("house nope"); slash("bogus")
    out = "\n".join(strip_colors(p) for p in g4.printed.values())
    assert "house: 114 (faction Horde)" in out and "BUILTIN SAMPLE" in out and "uiMapID: 85" in out and "usage:" in out, out
    test_shuttle_off()
    test_augur_provider()
    test_panel_load_requests()
    print("Wuwei harness: OK")


def test_augur_provider():
    """D-071: with Augur accepting, no post-call; rows(ctx) = plan line, short at depth 0, full at depth 1."""
    # Without Augur listening: the old post-call is registered and the spec is offered once.
    rt, ns = boot()
    g = rt.globals()
    offers = [r for r in g.REG.values() if r.e == "Augur.Provide"]
    assert len(offers) == 1 and offers[0].spec.accepted is None and len(g.postCalls) == 1

    # With Augur accepting.
    rt, ns = boot(extra="EventRegistry.TriggerEvent = function(self, e, spec) REG[#REG+1] = { e = e, spec = spec } if e == 'Augur.Provide' then spec.accepted = true end end")
    g = rt.globals()
    assert len(g.postCalls) == 0, "accepted: no own post-call"
    spec = [r for r in g.REG.values() if r.e == "Augur.Provide"][0].spec
    assert spec.addon == "Wuwei" and spec.kind == "item" and spec.order == 50
    g.WuweiDB.shuttle = True
    get = lambda ctx: [(strip_colors(r[1]), r[2], r.depth, r.color is not None) for r in (spec.rows(rt.eval(ctx)) or rt.table()).values()]
    ctx = lambda depth, id="4304": "{ id = %s, depth = %d }" % (id, depth)
    ns.Prices.Mode = rt.eval("function() return MODE end")
    g.MODE = "full"
    ns.Prices.Get = rt.eval("function() return nil end")  # no price data: price rows empty, the plan line alone
    rows = get(ctx(0))
    assert rows[0][0].startswith("Wuwei: SHUTTLE") and rows[0][2] == 0 and rows[0][3] is False, rows
    # Stub PriceRows to see the mode routing and ordering without price data.
    real = ns.Tooltip.PriceRows
    real(4304, None, "short"); real(4304, None, "full")           # the mode override runs the real code
    ns.Tooltip.PriceRows = rt.eval("function(id, data, mode) calls[#calls+1] = mode; return { { mode .. '-a' }, { mode .. '-b', '1g' } } end")
    g.calls = rt.table()
    r0 = get(ctx(0))
    assert [(x[0], x[1], x[2]) for x in r0] == [(r0[0][0], None, 0), ("short-a", None, 0), ("short-b", "1g", 0), ("full-a", None, 1), ("full-b", "1g", 1)], r0
    assert all(x[3] for x in r0[1:])                                   # price rows white
    r1 = get(ctx(1))
    assert [(x[0], x[2]) for x in r1[1:]] == [("full-a", 1), ("full-b", 1)], r1   # full instead of short
    assert r1[0][0].startswith("Wuwei:") and r1[0][2] == 0
    g.MODE = "short"
    rs = get(ctx(0))
    assert [(x[0], x[2]) for x in rs[1:]] == [("short-a", 0), ("short-b", 0)] and all(x[2] == 0 for x in rs), rs
    g.MODE = "off"
    ro = get(ctx(0))
    assert [x[2] for x in ro] == [0, 0, 0] and ro[1][0] == "off-a", ro
    g.MODE = "full"
    # Guards.
    assert spec.rows(rt.eval("{ depth = 0 }")) is None                 # nil id
    assert spec.rows(rt.eval("{ id = 'x', depth = 0 }")) is None       # non-number id
    rt.execute("issecretvalue = function(v) return v == 4304 end")
    assert spec.rows(rt.eval(ctx(0))) is None                          # secret id
    rt.execute("issecretvalue = nil")
    g.WuweiDB.tooltip = False; assert spec.rows(rt.eval(ctx(0))) is None; g.WuweiDB.tooltip = True
    g.WuweiDB.enabled = False; assert spec.rows(rt.eval(ctx(0))) is None; g.WuweiDB.enabled = True
    assert len(get(ctx(0, "1"))) == 4                                   # not in plan: no plan line


def test_shuttle_off():
    """D-028: default off = faction side only. SHUTTLE items fall back to their faction verdict (`alt`) or become
    information-only (INFO): never a panel row or a key-queue play, still a tooltip line."""
    rt, ns = boot(); g = rt.globals(); P = ns.Plan; slash = g.SlashCmdList["WUWEI"]
    assert g.WuweiDB.shuttle is False and not P.ShuttleOn()
    assert P.RawItem(4304).signal == "SHUTTLE" and P.Item(4304).signal == "SELL" and P.Item(4304).sellMin == 650
    assert P.Item(4304).buyMax is None and P.Item(4304).shuttle.sellMin == 1300           # shuttle numbers kept aside
    assert P.Item(3357).signal == "INFO" and P.Item(3357).buyMax is None                  # no alt: info only
    assert [p.id for p in P.Plays(114).values()] == [8153, 4304, 4338, 2589, 2772]       # Liferoot gone; 4304 by alt gain 11
    assert P.ShuttleHidden(114) == 2
    assert strip_colors(ns.Tooltip.Line(4304)) == "Wuwei: SELL ≥ 6s 50c · ref 6s · BW ≥ 13s (2.4×) shuttle off · 42m"
    assert strip_colors(ns.Tooltip.Line(3357)) == "Wuwei: SHUTTLE (off) → BW ≥ 65s (5.4×) · ref 12s · 42m"
    assert strip_colors(ns.Tooltip.Line(4338)) == "Wuwei: SELL ≥ 4s 20c · ref 3s 60c · 42m"   # non-shuttle untouched
    g.WuweiDB.panelMode = "plays"
    ah = g.mkAH(); ah.shown = True; g.fire("AUCTION_HOUSE_SHOW")
    f = ns.Panel.frame
    assert strip_colors(f.header.text).endswith("market: DEFLATION · shuttle off (2)"), f.header.text
    sigs = [strip_colors(f.rows[i].signal.text) for i in range(1, 16) if f.rows[i].shown]
    assert sigs == ["SELL", "SELL", "SELL", "BUY", "HOLD"], sigs
    slash("shuttle"); assert g.WuweiDB.shuttle is True and P.Item(3357).signal == "SHUTTLE"
    assert strip_colors(f.rows[1].signal.text) == "SHUTTLE" and "shuttle off" not in strip_colors(f.header.text)
    slash("shuttle off"); assert g.WuweiDB.shuttle is False
    slash("shuttle on"); assert g.WuweiDB.shuttle is True
    slash("shuttle off"); slash("status")
    out = "\n".join(strip_colors(p) for p in g.printed.values())
    assert "shuttle: off (faction AH only" in out and "shuttle: off (2 shuttle items shown as info only)" in out, out


def test_panel_load_requests():
    """An item whose name never loads is requested once, however often the panel refreshes; load results for items the
    panel never asked for do not refresh it."""
    rt, ns = boot(); g = rt.globals()
    g.WuweiDB.shuttle = True                                         # Liferoot is row 1 only with the shuttle on
    g.NAMES[3357] = None
    g.WuweiDB.panelMode = "plays"
    ah = g.mkAH(); ah.shown = True; g.fire("AUCTION_HOUSE_SHOW")
    f = ns.Panel.frame
    for _ in range(5): ns.Panel.Refresh()
    g.fire("ITEM_DATA_LOAD_RESULT", 3357, False)                    # load failed: refresh, but no second request
    for _ in range(3): ns.Panel.Refresh()
    assert list(g.loadReq.values()) == [3357], list(g.loadReq.values())
    assert f.rows[1].name.text == "item:3357"
    g.NAMES[3357] = "Liferoot"                                       # now loadable, but nobody told the panel
    g.fire("ITEM_DATA_LOAD_RESULT", 99999, True)                     # an item the panel never requested
    g.fire("ITEM_DATA_LOAD_RESULT", 4304, True)                      # in the plan, named, never requested
    assert f.rows[1].name.text == "item:3357"                        # no refresh happened
    g.fire("ITEM_DATA_LOAD_RESULT", 3357, True)
    assert f.rows[1].name.text == "Liferoot" and list(g.loadReq.values()) == [3357]


def smoke_generated_plan():
    """If the pipeline has exported a real Plan.lua, it must load and yield plays and tooltips without errors."""
    if not (ROOT / "Data/Plan.lua").exists():
        return "skipped (no generated plan)"
    rt, ns = boot(use_generated_plan=True)
    assert ns.PLAN is not None and not ns.Plan.IsBuiltin()
    n114 = len(list(ns.Plan.Plays(114, 15).values()))
    n117 = len(list(ns.Plan.Plays(117, 15).values()))
    assert n114 > 0, "generated plan has no plays for 114"
    return f"generated plan OK: {n114} plays at 114, {n117} at 117, regime {ns.Plan.Regime(114)}"


if __name__ == "__main__":
    main()
    print(smoke_generated_plan())
