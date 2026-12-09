"""Carry list and snipe harness for addons/Wuwei (Carry.lua D-073, Keys.lua snipe D-074): the smuggle plan in the key queue, the tooltip line, and
the listing verdict + opt-in price fill in the post box.

  uv run --no-project --with lupa python tools/luatest/wuwei_carry_test.py
Reuses the Phase 1/2 and keys mocks with a fabricated ns.CARRY (mock server time 2026-11-09T07:42:00Z).
"""
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_phase2_test as p2  # noqa: E402
import wuwei_keys_test as pk  # noqa: E402

strip = p1.strip_colors

CARRY_EXTRA = r"""
ITEMS = {}   -- itemKey.itemID -> { {buyout, qty, own} } item search results the sell frame loaded
fullItems = {}
C_AuctionHouse.GetNumItemSearchResults = function(key) return ITEMS[key.itemID] and #ITEMS[key.itemID] or 0 end
C_AuctionHouse.GetItemSearchResultInfo = function(key, i)
  local r = ITEMS[key.itemID] and ITEMS[key.itemID][i]
  return r and { itemKey = key, buyoutAmount = r[1], quantity = r[2] or 1, containsOwnerItem = r[3] or false } or nil
end
C_AuctionHouse.HasFullItemSearchResults = function(key) return fullItems[key.itemID] or false end
C_AuctionHouse.HasFullCommoditySearchResults = function(id) return false end
copper = true
C_AuctionHouse.SupportsCopperValues = function() return copper end
filledWith = {}
-- Blizzard's LargeMoneyInputFrame:SetAmount writes copper, silver, gold in turn, and every write fires the frame's
-- UpdatePostState (MoneyInputFrame.lua:101): the mock does the same, so a fill made inside the hook gets clobbered.
function mkPriceInput(f)
  f.PriceInput = { SetAmount = function(self, v, blizzard)
    if not blizzard then filledWith[#filledWith+1] = v end
    local g, sv, c = math.floor(f.price / 10000), math.floor(f.price / 100) % 100, f.price % 100
    c = v % 100;                       f.price = g * 10000 + sv * 100 + c; f:UpdatePostState()
    sv = math.floor(v / 100) % 100;    f.price = g * 10000 + sv * 100 + c; f:UpdatePostState()
    g = math.floor(v / 10000);         f.price = g * 10000 + sv * 100 + c; f:UpdatePostState()
  end }
  f.GetDefaultPrice = function() return 10000 end
end
-- Blizzard's own price writes (SetItem's default, UpdatePriceSelection's best entry) go through the same input.
function blizzSet(f, v) f.PriceInput:SetAmount(v, true) end
timers = {}
C_Timer = { After = function(_, fn) timers[#timers+1] = fn end }
function flushTimers() local t = timers timers = {} for _, fn in ipairs(t) do fn() end return #t end
"""

FIXTURE = r"""
return function(ns)
  ns.CARRY = { generated = "2026-11-09T06:00:00Z", items = {
    { id = 7976, buyMax = 49000, qty = 2, ask = 98800, min = 66295, note = "wall 18g70s" },
    { id = 16051, buyMax = 8900, qty = 1, ask = 87000 },
    { id = 3357, buyMax = 4000, qty = 5, ask = 9000 },     -- also a SHUTTLE play in the builtin plan: listed once
    { id = 999, ask = 5000 },                              -- no buy limit: sell side only
    { id = 1, buyMax = 100 },                              -- no ask: ignored
  } }
end
"""


def boot():
    rt, ns = p1.boot(extra=p2.EXTRA + pk.KEYS_EXTRA + CARRY_EXTRA)
    g = rt.globals()
    g.WuweiDB.shuttle = True
    rt.execute(FIXTURE)(ns)
    g.__wuwei_ns = ns
    g.mkAH3()
    g.fire("AUCTION_HOUSE_SHOW")
    return rt, ns, g


def at_blackwater(g):
    g.zone, g.subzone = "Gadgetzan", ""
    g.__wuwei_ns.House.ResetProbe()


def test_item_and_defaults():
    rt, ns, g = boot()
    C = ns.Carry
    e = C.Item(7976)
    assert (e.buyMax, e.qty, e.ask, e.min, e.note) == (49000, 2, 98800, 66295, "wall 18g70s")
    assert C.Item(16051).min == 12824          # blank min: (buyMax + max(20s, 15 %)) / 0.85, as the pipeline computes
    assert C.Item(999).buyMax is None and C.Item(999).min == 0
    assert C.Item(1) is None and C.Item(424242) is None
    g.WuweiDB.carry = False
    assert C.Item(7976) is None and len(C.Plays(114)) == 0           # toggle off
    g.WuweiDB.carry = True
    g.server = g.server + 2 * 86400
    assert C.Item(7976) is None, "a list older than STALE is ignored"


def test_plays_and_queue():
    rt, ns, g = boot()
    ids = [p.id for p in ns.Carry.Plays(114).values()]
    assert ids == [7976, 16051, 3357], ids                          # plan order; the no-buy-limit entry is sell side only
    ns.Keys.Rebuild()
    q = [p.id for p in ns.Keys.state.queue.values()]
    assert q[:3] == [7976, 16051, 3357] and q.count(3357) == 1, q   # carry leads, no duplicate of the plan's play
    play = ns.Keys.state.queue[1]
    assert play.item.signal == "CARRY" and play.item.mode == "buy" and ns.Keys.Mode(play, 114) == "buy"
    assert ns.Carry.Plays(117)[1].item.mode == "sell"               # the same line at its sell house (D-079)
    head, step = pk.banner(g)
    assert "CARRY" in head and "≤ 4g 90s ×2 → BW 9g 88s" in head, head
    at_blackwater(g)
    ns.Keys.Rebuild()
    q = [p.id for p in ns.Keys.state.queue.values()]
    assert q[:4] == [7976, 16051, 3357, 999], q
    assert ns.Plan.Rule(ns.Keys.state.queue[1].item, 117) == "post 9g 88s (min 6g 62s 95c)"


def test_reverse_route_blackwater_to_horde():
    """D-079: a line routed 117 -> 114 buys at Blackwater and posts at Horde with the 5 % cut; the default route is unchanged."""
    rt, ns, g = boot()
    rt.execute("""CARRY_NS = ...""", ns)
    g.CARRY_NS.CARRY["items"][6] = rt.eval("{ id = 1180, from = 117, to = 114, buyMax = 8900, qty = 1, ask = 25000 }")
    C = ns.Carry
    e = C.Item(1180)
    assert e["from"] == 117 and e.to == 114 and abs(e.cut - 0.05) < 1e-9
    assert e.min == math.ceil((8900 + 2000) / 0.95), e.min          # the default floor uses the 5 % cut
    bw = {p.id: p.item.mode for p in C.Plays(117).values()}
    hd = {p.id: p.item.mode for p in C.Plays(114).values()}
    assert bw[1180] == "buy" and hd[1180] == "sell", (bw, hd)
    assert bw[7976] == "sell" and hd[7976] == "buy"                 # default route: buy at Horde, sell at Blackwater
    assert 999 not in hd and bw[999] == "sell"                      # no buy limit: only at its sell house
    assert C.Rule(e, 117) == "≤ 89s ×1 → Horde 2g 50s"
    assert C.Rule(e, 114).startswith("post 2g 50s")
    v = C.Verdict(e, rt.eval("{ ready = true }"), None)
    assert v.action == "post" and v.net == round(25000 * 0.95 - 8900), v.net


def test_queue_follows_bags():
    """D-080: sells queue only while held; carry buys cap at qty - held and drop at qty; posting re-gates the queue."""
    rt, ns, g = boot()
    rt.execute("""BAGS = { [16051] = 1, [999] = 3, [1180] = 1 }
      C_Item.GetItemCount = function(id, bank) assert(not bank) return BAGS[id] or 0 end""")
    rt.execute("CARRY_NS = ...", ns)
    g.CARRY_NS.CARRY["items"][6] = rt.eval("{ id = 1180, from = 117, to = 114, buyMax = 8900, qty = 2, ask = 25000 }")
    at_blackwater(g)
    K = ns.Keys
    K.Rebuild()
    q = [(p.id, K.Mode(p, 117), p.item.qtyCap) for p in K.state.queue.values()]
    assert [x[0] for x in q][:3] == [16051, 999, 1180], q          # held sells first (7976, 3357 not held: dropped)
    assert q[2][1] == "buy" and q[2][2] == 1, q                     # reverse buy: qty 2, 1 held -> 1 left
    assert [p.item.qtyCap for p in ns.Carry.Plays(117).values() if p.id == 1180] == [2]   # the carry play is untouched
    g.BAGS[16051] = 0                                               # posted the last one
    g.fire("BAG_UPDATE_DELAYED")
    assert K.state.queue[K.state.idx].id == 999, [p.id for p in K.state.queue.values()]
    pk.press(g, "skip")
    assert K.state.queue[K.state.idx].id == 1180
    g.BAGS[1180] = 2                                                # bought the rest: the buy drops
    g.fire("BAG_UPDATE_DELAYED")
    assert 1180 not in [p.id for p in K.state.queue.values()]


def test_carry_commodity_buy_uses_the_guard():
    rt, ns, g = boot()
    K = ns.Keys
    K.Rebuild()
    while K.state.queue[K.state.idx].id != 3357:
        pk.press(g, "skip")
    pk.press(g, "accept")                                       # search
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 3357)
    pk.press(g, "accept")                                       # start: capped at qty 5 (40 units are under 40s)
    assert pk.calls(g)[-1] == ("Start", 3357, 5), pk.calls(g)


def test_tooltip_line():
    rt, ns, g = boot()
    assert strip(ns.Tooltip.Line(7976)) == "Wuwei: CARRY ≤ 4g 90s ×2 → BW 9g 88s · wall 18g70s · have 0 · 1h"
    at_blackwater(g)
    assert strip(ns.Tooltip.Line(7976)) == "Wuwei: CARRY → BW 9g 88s (min 6g 62s 95c) · wall 18g70s · have 0 · 1h"
    assert strip(ns.Tooltip.Line(999)).startswith("Wuwei: CARRY → BW 50s (min 0c)")


def verdict(rt, ns, id_, live, basis=None):
    e = ns.Carry.Item(id_)
    return ns.Carry.Verdict(e, rt.table_from(live) if live is not None else None, basis)


def test_verdict_rules():
    rt, ns, g = boot()
    v = verdict(rt, ns, 7976, None)
    assert v.action == "wait"
    v = verdict(rt, ns, 7976, {"ready": True})
    assert (v.action, v.price, v.net) == ("post", 98800, 34980), (v.action, v.price, v.net)  # 0.85 x 9g88 - 4g90
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 187000})
    assert (v.action, v.price) == ("post", 98800)                   # the wall is above the ask: keep the ask
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 98800})
    assert (v.action, v.price) == ("post", 98800)                   # a listing at the ask: post at the ask
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 95000, "below": 2})
    # D-115: match the cheapest other listing, never 1c under it
    assert (v.action, v.price) == ("match", 95000) and "2 under the ask" in strip(v.text)
    assert "→ match at 9g 50s" in strip(v.text), strip(v.text)
    # D-120: the floor is max(min, break-even on the basis): 6g 62s 95c here. 80 % of the ask (79040) no longer gates;
    # a match under it is marked deep.
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 79040})
    assert (v.action, v.price, v.deep) == ("match", 79040, None), (v.action, v.deep)
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 79039})
    assert (v.action, v.price, v.deep, v.floor) == ("match", 79039, True, 66295)
    assert strip(v.text).endswith("· deep cut: 20% under the plan ask"), strip(v.text)
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 66295})
    assert (v.action, v.price) == ("match", 66295)                  # matching at the floor is allowed
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 66294})
    assert v.action == "hold" and v.price is None and "HOLD" in strip(v.text), strip(v.text)
    assert (v.override, v.overrideWhy) == (66295, "your min")
    # A line with no min and no cost (sell side only): 80 % of the ask still gates, nothing else would.
    v = verdict(rt, ns, 999, {"ready": True, "lowest": 3999})
    assert v.action == "hold" and v.floor == 4000 and v.override is None, (v.action, v.floor)
    # A real cost basis above the plan's buy limit lifts the floor to break-even after the cut.
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 85000}, 80000)
    assert v.action == "hold" and v.floor == 94118, v.floor
    # No copper values at this house: every listing is whole silver, so the match is the listing's own price.
    v = verdict(rt, ns, 7976, {"ready": True, "lowest": 95000, "step": 100})
    assert v.price == 95000


def sell_item(g, ah, item, price=0):
    itf = ah.ItemSellFrame
    g.mkPriceInput(itf)
    itf.shown = True; itf.item = g.mkLoc(item); itf.dur = 2; itf.qty = 1; itf.price = price
    itf.listDisplayedItemKey = g.C_AuctionHouse.MakeItemKey(item)
    itf.UpdatePostState(itf)
    return itf


def pick(g, itf, item):
    """Blizzard's pick, in its order: the base SetItem writes the default price while listDisplayedItemKey still holds
    the previous item's key (ItemSellFrame.lua:356-362), then the key moves to this item."""
    itf.item = g.mkLoc(item)
    g.blizzSet(itf, 10000)
    itf.listDisplayedItemKey = g.C_AuctionHouse.MakeItemKey(item)


def box(g):
    return strip(g.WuweiPostFrame.text.text)


def test_post_box_listing_mode():
    rt, ns, g = boot()
    at_blackwater(g)
    ah = g.AuctionHouseFrame
    itf = sell_item(g, ah, 7976)
    txt = box(g)
    assert txt.startswith("CARRY plan: ask 9g 88s · floor 6g 62s 95c · bought ≤ 4g 90s\nwaiting for the listings"), txt
    rt.execute("ITEMS[7976] = { { 1870000 }, { 95000, 1, true } }")  # someone's wall at 187g; our own 9g50s skipped
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "cheapest other 187g: post at the plan ask 9g 88s · net +3g 49s 80c/u" in box(g), box(g)
    assert len(g.filledWith) == 0, "nothing is written without the key"
    rt.execute("ITEMS[7976] = { { 90000 }, { 95000 } }")
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "cheaper since the plan: cheapest 9g (2 under the ask) → match at 9g" in box(g), box(g)
    # At a faction house the post box has no carry lines.
    g.zone, g.subzone = "Orgrimmar", ""
    ns.House.ResetProbe()
    itf.UpdatePostState(itf)
    assert "CARRY" not in box(g)


def test_accept_sets_the_price():
    """D-101: the Accept key sets the carry price; nothing is written until it is pressed."""
    rt, ns, g = boot()
    at_blackwater(g)
    ah = g.AuctionHouseFrame
    ah.shown = True
    rt.execute("ITEMS[7976] = { { 90000 } }")
    itf = sell_item(g, ah, 7976, price=10000)                   # Blizzard's vendor-based default
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey); g.flushTimers()
    assert len(g.filledWith) == 0 and "Accept sets 9g · Skip: next play" in box(g), box(g)
    g.Wuwei_Accept()
    assert list(g.filledWith.values()) == [90000] and itf.price == 90000, (list(g.filledWith.values()), itf.price)
    assert "Accept: the price is already 9g; click Blizzard's Post" in box(g), box(g)
    itf.price = 85000; itf.UpdatePostState(itf); g.flushTimers()   # a typed price stays until the next press
    assert itf.price == 85000
    g.Wuwei_Accept()
    assert itf.price == 90000                                   # D-115: matched, not 1c under
    # HOLD: the first press explains and writes nothing; a second press sets the override (D-115), never the plan ask.
    # Under the min (6g 62s 95c): the override is the min itself.
    rt.execute("ITEMS[7976] = { { 60000 } }")
    g.blizzSet(itf, 60000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "Accept twice sets 6g 62s 95c (your min)" in box(g), box(g)
    n = len(g.filledWith); before = len(g.printed)
    g.Wuwei_Accept()
    assert len(g.filledWith) == n and itf.price == 60000
    assert "set 6g 62s 95c (your min) anyway" in pk.out_since(g, before), pk.out_since(g, before)
    g.Wuwei_Accept()
    assert itf.price == 66295 and len(g.filledWith) == n + 1, itf.price
    # Above the min but under 80 % of the ask (7g 90s 40c): D-120, a match (marked deep) on the first press.
    rt.execute("ITEMS[7976] = { { 70000 } }")
    g.blizzSet(itf, 10000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "deep cut: 29% under the plan ask" in box(g), box(g)
    g.Wuwei_Accept()
    assert itf.price == 70000 and 98800 not in list(g.filledWith.values())
    # Not on the carry list: the box is left alone.
    rt.execute("ITEMS[4338] = { { 900 } }")
    pick(g, itf, 4338); g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    n = len(g.filledWith)
    g.Wuwei_Accept()
    assert len(g.filledWith) == n and itf.price == 10000
    # No item in the sell frame: Accept does its usual job (the press isn't taken).
    itf.shown = False
    assert ns.Post.KeyPress() is False


def test_accept_on_every_item_not_just_the_first():
    # The 0.14.0 bug: after the first item, picking the next one judged it on the previous item's listings. The key
    # must judge each item on its own listings.
    rt, ns, g = boot()
    at_blackwater(g)
    ah = g.AuctionHouseFrame
    ah.shown = True
    rt.execute("ITEMS[7976] = { { 1870000 } }; ITEMS[16051] = { { 94100 } }; ITEMS[3357] = { { 12000 } }")
    itf = sell_item(g, ah, 7976, price=10000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    g.Wuwei_Accept()
    assert itf.price == 98800                                   # Spike plans: the plan ask
    for item, want in ((16051, 87000), (3357, 9000), (7976, 98800)):
        pick(g, itf, item)
        g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
        g.blizzSet(itf, {16051: 94100, 3357: 12000, 7976: 1870000}[item])   # Blizzard's UpdatePriceSelection
        g.Wuwei_Accept()
        assert itf.price == want, (item, itf.price, want)
        assert "the price is already" in box(g), box(g)


def test_live_item_results_are_per_unit_d121():
    """P-028 / D-121: an item search result's buyoutAmount is already per unit, also for quantity > 1. Five copies at
    9g 50s each must read 9g 50s (not 1g 90s), and `below` counts units."""
    rt, ns, g = boot()
    at_blackwater(g)
    rt.execute("ITEMS[7976] = { { 95000, 5 }, { 99000, 2 }, { 50000, 3, true } }")   # the last one is ours: skipped
    itf = sell_item(g, g.AuctionHouseFrame, 7976)
    live = ns.Carry.Live(itf, False, 7976, 98800, itf.item)
    assert (live.lowest, live.first, live.below) == (95000, 50000, 5), (live.lowest, live.first, live.below)
    v = ns.Carry.Verdict(ns.Carry.Item(7976), live, None)
    assert (v.action, v.price) == ("match", 95000), (v.action, v.price)   # was a phantom HOLD at 19000
    # commodities: other sellers' units under the ask, not price rows
    rt.execute("LISTINGS[7976] = { { 4, 90000 }, { 3, 95000 }, { 9, 120000 } }")
    rt.execute("function C_AuctionHouse.GetCommoditySearchResultInfo(id, i) local r = LISTINGS[id] and LISTINGS[id][i] "
               "return r and { itemID = id, quantity = r[1], unitPrice = r[2], numOwnerItems = (i == 1) and 1 or 0 } or nil end")
    live = ns.Carry.Live(None, True, 7976, 98800)
    assert (live.lowest, live.below) == (90000, 6), (live.lowest, live.below)


def test_live_ignores_the_previous_items_listings():
    rt, ns, g = boot()
    at_blackwater(g)
    ah = g.AuctionHouseFrame
    rt.execute("ITEMS[7976] = { { 90000 } }")
    itf = sell_item(g, ah, 7976)
    itf.item = g.mkLoc(16051)                                   # picked, key not moved yet
    live = ns.Carry.Live(itf, False, 16051, 87000)
    assert not live.ready


def test_no_purchase_api_in_carry():
    src = (p1.ROOT / "Carry.lua").read_text()
    for name in ("StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "PlaceBid", "PostItem", "PostCommodity",
                 "CancelAuction", "SendSearchQuery"):
        assert name not in src, name


def test_snipe_judge():
    rt, ns, g = boot()
    J = lambda res, **o: ns.Keys.SnipeJudge(rt.table_from([rt.table_from(r) for r in res]), rt.table_from(o))
    res = [{"unitPrice": 700, "quantity": 60}, {"unitPrice": 1000, "quantity": 2000}]
    j = J(res, cut=0.05, depUnit=0)
    assert (j.wall, j.max, j.avail, j.cost, j.listed) == (1000, 800, 60, 42000, 2060)  # wall at depth 206
    # The deposit is refunded on a sale: only deposit x P(expire) counts. No sales rate known: P = 0.5.
    j = J(res, cut=0.05, depUnit=600)
    assert j.max == 590                                    # (950 - 300) / 1.10
    j = J(res, cut=0.05, depUnit=600, perDay=5000)         # 0.4 days of supply: P = 0.1
    assert j.max == 800                                    # (950 - 60) / 1.10 = 809, capped at 80 % of the wall
    j = J([{"unitPrice": 700, "quantity": 60, "numOwnerItems": 60}, {"unitPrice": 1000, "quantity": 2000}], cut=0.05)
    assert j.avail == 0                                    # your own stack is no snipe
    j = J(res, cut=0.05, sells=800, n=10)
    assert j.inflated and j.avail == 0                     # wall 1000 > 1.2 x 7-day sales 800: refuse
    j = J(res, cut=0.05, sells=800, n=10, fixed=650)
    assert j.fixed and j.max == 650 and not j.inflated and j.avail == 0   # a hand-set price wins; 700 is over it
    assert J([], cut=0.05) is None


def test_snipe_silk_cloth_regression():
    # Owner, 11-28: "The snipe price for silk cloth is set for <= 86c ... I've seen listings for 1s 56c". Silk Cloth:
    # vendor 1s50c, market ~2s, ~42k sold a day at Horde. 0.14.0 charged the whole 24 h deposit (90c) as a cost.
    rt, ns, g = boot()
    J = lambda res, **o: ns.Keys.SnipeJudge(rt.table_from([rt.table_from(r) for r in res]), rt.table_from(o))
    book = [{"unitPrice": 156, "quantity": 40}, {"unitPrice": 197, "quantity": 3000}, {"unitPrice": 200, "quantity": 22000}]
    j = J(book, cut=0.05, depUnit=150 * 0.025 * 8, perDay=42278)
    assert j.wall == 197 and j.max == 157 and j.avail == 40, (j.wall, j.max, j.avail)   # 80 % of the wall binds; 0.14.0 gave 86c


def test_snipe_vendor_floor():
    # D-077: units under the vendor price are bought whatever the wall says: no relist needed.
    rt, ns, g = boot()
    J = lambda res, **o: ns.Keys.SnipeJudge(rt.table_from([rt.table_from(r) for r in res]), rt.table_from(o))
    book = [{"unitPrice": 109, "quantity": 3}, {"unitPrice": 140, "quantity": 50}, {"unitPrice": 160, "quantity": 5000}]
    j = J(book, cut=0.05, vendor=150)                       # wall 160: auto 128; vendor floor 149 wins
    assert j.max == 149 and j.vendorMax == 149 and j.vendorUnits == 53 and j.avail == 53, (j.max, j.vendorUnits, j.avail)
    j = J(book, cut=0.05, vendor=150, sells=100, n=10)      # inflated wall: only the under-vendor units
    assert j.inflated and j.max == 149 and j.avail == 53
    j = J(book, cut=0.05, sells=100, n=10)                  # inflated, no vendor value: nothing, as before
    assert j.inflated and j.avail == 0
    j = J(book, cut=0.05, vendor=150, fixed=120)            # a hand-set price under vendor: the vendor floor still buys
    assert j.max == 149 and j.avail == 53
    j = J(book, cut=0.05, vendor=100)                       # vendor under everything: auto price as usual
    assert j.max == 128 and j.vendorUnits == 0 and j.avail == 3


def test_post_fill_settings_dropped():
    # D-101: the auto-fill is gone; its saved settings are cleared and the old command only points at the key.
    rt, ns = p1.boot(extra=p2.EXTRA + pk.KEYS_EXTRA + CARRY_EXTRA + "\nWuweiDB = { postFill = true, postFillSet = true }")
    g = rt.globals()
    assert g.WuweiDB.postFill is None and g.WuweiDB.postFillSet is None
    g.SlashCmdList["WUWEI"]("post fill on")
    assert g.WuweiDB.postFill is None


def test_parse_money():
    rt, ns, g = boot()
    P = ns.Keys.ParseMoney
    assert P("1s60") == 160 and P("1s 56c") == 156 and P("2g") == 20000 and P("156") == 156 and P("1g2s3c") == 10203
    assert P("2g50") == 25000 and P("1c5") is None
    assert P("abc") is None and P("") is None and P("1x") is None


def snipe_boot():
    rt, ns, g = boot()
    rt.execute("LISTINGS[4306] = { { 60, 700 }, { 2000, 1000 } }")
    g.SlashCmdList["WUWEI"]("snipe 4306")
    return rt, ns, g


def snipe(g):
    g.pressNo += 1
    g.Wuwei_Snipe()


def test_snipe_flow():
    rt, ns, g = snipe_boot()
    K, SN = ns.Keys, ns.Keys.snipe
    snipe(g)
    assert SN.phase == "searching" and len(g.sent) == 1 and pk.calls(g) == []
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    assert SN.phase == "ready" and "HIT: 60 at ≤ 8s" in pk.banner(g)[1], pk.banner(g)
    assert [r for r in g.WuweiDB.snipeLog.values() if r.ev == "seen"][0].avail == 60  # D-092: ev rows
    snipe(g)
    assert pk.calls(g) == [("Start", 4306, 60)] and SN.phase == "quoting"
    g.fire("COMMODITY_PRICE_UPDATED", 700, 42000)
    assert "CONFIRM 60 for 4g 20s" in pk.banner(g)[1]
    snipe(g)
    assert pk.calls(g)[-1] == ("Confirm", 4306, 60) and SN.phase == "purchasing"
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    assert SN.phase == "idle" and [r for r in g.WuweiDB.snipeLog.values() if r.ev == "bought"][0].qty == 60
    lines = list(K.SnipeLogLines().values())
    assert any("1 refreshes, 1 with cheap units (60 units seen), 60 bought" in strip(x) for x in lines), lines


def test_snipe_missed_and_stale():
    rt, ns, g = snipe_boot()
    SN = ns.Keys.snipe
    snipe(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); snipe(g)
    g.fire("COMMODITY_PRICE_UPDATED", 950, 57000)          # the cheap stacks went to someone else
    snipe(g)
    assert pk.calls(g)[-1] == ("Cancel",) and SN.phase == "idle"
    # Results older than FRESH: the press refreshes instead of buying on a stale book.
    snipe(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    g.now += ns.Keys.SNIPE.FRESH + 1
    n = len(pk.calls(g)); snipe(g)
    assert len(pk.calls(g)) == n and len(g.sent) == 3
    # A quote that never answers is cancelled on the next press after QUOTE_WAIT.
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); snipe(g)
    assert SN.phase == "quoting"
    g.now += ns.Keys.SNIPE.QUOTE_WAIT + 1; snipe(g)
    assert pk.calls(g)[-1] == ("Cancel",) and SN.phase == "idle"


def test_snipe_and_plays_exclude_each_other():
    rt, ns, g = snipe_boot()
    snipe(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); snipe(g)   # snipe quote in flight
    before = len(g.printed); pk.press(g, "accept")
    assert "A snipe is in progress" in pk.out_since(g, before)
    g.SlashCmdList["WUWEI"]("snipe off")
    assert ns.Keys.snipe.id is None
    g.SlashCmdList["WUWEI"]("snipe |cff9d9d9d|Hitem:4306::::::::60:::::|h[Silk Cloth]|h|r")
    assert ns.Keys.snipe.id == 4306 and ns.Keys.snipe.fixed is None
    g.SlashCmdList["WUWEI"]("snipe |cffffffff|Hitem:4306::::::::60:::::|h[Silk Cloth]|h|r 1s60")
    assert ns.Keys.snipe.id == 4306 and ns.Keys.snipe.fixed == 160
    g.SlashCmdList["WUWEI"]("snipe 4306 1s 58c")
    assert ns.Keys.snipe.fixed == 158
    before = len(g.printed); g.SlashCmdList["WUWEI"]("snipe 4306 cheap")
    assert "usage" in pk.out_since(g, before) and ns.Keys.snipe.fixed == 158   # a bad price changes nothing


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
    print("Wuwei carry harness: OK")


if __name__ == "__main__":
    main()
