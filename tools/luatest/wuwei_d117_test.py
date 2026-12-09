"""Wuwei SPEC D-117: the sell queue. With /wuwei keys sell on, at the sell house `]` loads the next carry item from the
bags into Blizzard's Sell tab, a second `]` prices it, `[` holds it for this visit and loads the next.

  uv run --no-project --with lupa python tools/luatest/wuwei_d117_test.py
Reuses the carry mocks (Data: 7976 ask 9g88s min 6g62s95c; 16051 ask 8g70s buy limit 89s; 999 ask 50s) at Blackwater.
The mock SetPostItem loads the item sell frame the way Blizzard's does (ClearPostItem, then SetItem).
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402

pk = pc.pk

SETUP = r"""
local ns = ...
COUNTS = { [7976] = 1, [16051] = 2, [999] = 1 }
C_Item.GetItemCount = function(id) return COUNTS[id] or 0 end
BAGS = { [1] = { [1] = 7976, [2] = 16051, [3] = 999 } }
NAMES[7976], NAMES[16051], NAMES[999] = "Spike Plans", "Leggings Pattern", "Odd Trinket"
-- snapshot floors at Blackwater (house index 2): 7976 under its min (likely hold), 16051 and 999 matchable
ns.PRICES = { houses = { 114, 117 }, items = { [7976] = ";60000", [16051] = ";86000", [999] = ";4000" } }
listing = true
local ah = AuctionHouseFrame
ah.IsListingAuctions = function() return listing end
mkPriceInput(ah.ItemSellFrame)
ah.SetPostItem = function(self, loc)
  self.postItem[#self.postItem + 1] = loc
  local f = self.ItemSellFrame
  self.CommoditiesSellFrame.shown = false
  f.shown = true; f.item = mkLoc(loc.itemID); f.qty = 1; f.price = 10000
  f.listDisplayedItemKey = C_AuctionHouse.MakeItemKey(loc.itemID)
  f:UpdatePostState()
end
"""


def boot(on=True):
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute(SETUP, ns)
    g.WuweiDB.keysSellSelect = on or None
    g.fire("AUCTION_HOUSE_CLOSED"); g.fire("AUCTION_HOUSE_SHOW")
    return rt, ns, g


def ids(ns):
    return [p.id for p in ns.Keys.state.queue.values()]


def posted(g):
    return [l.itemID for l in g.AuctionHouseFrame.postItem.values()]


def results(rt, g, item, unit):
    rt.execute("ITEMS[%d] = { { %d } }" % (item, unit))
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", g.AuctionHouseFrame.ItemSellFrame.listDisplayedItemKey)


def test_queue_order_profit_first_likely_hold_last():
    rt, ns, g = boot()
    q = ids(ns)
    assert q[:3] == [16051, 999, 7976], q                     # 2 x (8g60 x 0.85 - 89s) > 1 x 34s; 7976 would HOLD
    assert ns.Keys.state.queue[3].item.likelyHold
    assert ns.Keys.state.queue[1].item.likelyHold is None
    head, step = pk.banner(g)
    assert head.startswith("[1/") and "Leggings Pattern ×2 in bags" in head, head
    assert step.startswith("Accept: load it into the Sell tab · Skip: hold this one, load the next"), step
    # off: the carry list order, no tags
    g.SlashCmdList["WUWEI"]("keys sell off")
    assert ids(ns)[:3] == [7976, 16051, 999], ids(ns)
    assert pk.banner(g)[1].startswith("Pick it in the Sell tab"), pk.banner(g)


def test_reposts_go_last_in_sell_mode():
    rt, ns, g = boot()
    rt.execute("""local ns = ...
      ns.Repost.Plays = function() return { { id = 2589, gain = 1,
        item = { signal = "REPOST", mode = "repost", sellMin = 90, repost = { auction = 1, suggest = 90 } } } } end""", ns)
    ns.Keys.Rebuild()
    assert ids(ns)[0] == 16051 and ids(ns)[-1] == 2589, ids(ns)
    g.SlashCmdList["WUWEI"]("keys sell off")
    assert ids(ns)[0] == 2589, ids(ns)                         # D-090 order while the sell queue is off


def test_accept_loads_then_prices_then_says_post():
    rt, ns, g = boot()
    ah = g.AuctionHouseFrame
    n = len(g.printed)
    pk.press(g, "accept")                                      # empty Sell tab: load the first play from the bags
    assert posted(g) == [16051] and ns.Keys.Loaded() == 16051
    assert "Leggings Pattern loaded (1/" in pk.out_since(g, n), pk.out_since(g, n)
    assert pk.calls(g) == [] and len(g.sent) == 0              # no purchase, post or search call
    assert pk.banner(g)[1].startswith("Accept: set the price"), pk.banner(g)
    results(rt, g, 16051, 86000)
    pk.press(g, "accept")                                      # loaded: the D-101 price key (D-115: match)
    assert ah.ItemSellFrame.price == 86000 and posted(g) == [16051]
    n = len(g.printed); k = len(g.filledWith)
    pk.press(g, "accept")                                      # already at the Wuwei price: no write
    assert len(g.filledWith) == k and "already 8g 60s" in pk.out_since(g, n), pk.out_since(g, n)


def test_skip_holds_and_loads_the_next_without_repricing_the_old_one():
    rt, ns, g = boot()
    ah = g.AuctionHouseFrame
    pk.press(g, "accept")
    results(rt, g, 16051, 86000)
    n = len(g.printed)
    pk.press(g, "skip")                                        # not this one: held, next loaded
    assert posted(g) == [16051, 999] and ns.Keys.Loaded() == 999, posted(g)
    assert 16051 not in ids(ns) and "Held Leggings Pattern for this visit." in pk.out_since(g, n)
    results(rt, g, 999, 4000)
    pk.press(g, "accept")                                      # prices the NEW item
    assert ah.ItemSellFrame.price == 4000 and 86000 not in list(g.filledWith.values())
    # the last sell play held: the next Accept doesn't price the held item, it goes on to the queue
    pk.press(g, "skip")                                        # 999 held, 7976 (likely hold) loaded
    assert ns.Keys.Loaded() == 7976
    assert "(likely hold)" in pk.banner(g)[0], pk.banner(g)
    n = len(g.printed)
    pk.press(g, "skip")
    assert "no more items to sell here" in pk.out_since(g, n), pk.out_since(g, n)
    k = len(g.filledWith); pk.press(g, "accept")
    assert len(g.filledWith) == k                              # the held 7976 in the frame is not priced
    # a new AH visit forgets the holds
    g.fire("AUCTION_HOUSE_CLOSED"); g.fire("AUCTION_HOUSE_SHOW")
    assert ids(ns)[:3] == [16051, 999, 7976], ids(ns)


def test_hand_picked_off_list_item_then_second_press_loads_the_queue():
    rt, ns, g = boot()
    itf = g.AuctionHouseFrame.ItemSellFrame
    itf.shown = True; itf.item = g.mkLoc(4338); itf.listDisplayedItemKey = g.C_AuctionHouse.MakeItemKey(4338)
    itf.UpdatePostState(itf)
    n = len(g.printed)
    pk.press(g, "accept")
    out = pk.out_since(g, n)
    assert "Mageweave Cloth isn't on the carry list for this house" in out and "to load Leggings Pattern instead" in out, out
    assert posted(g) == []
    pk.press(g, "accept")                                      # within 5 s: load the queue's item
    assert posted(g) == [16051] and ns.Keys.Loaded() == 16051
    # outside the window the first press only warns again
    itf.item = g.mkLoc(4338); itf.UpdatePostState(itf)
    pk.press(g, "accept"); g.now += 6; pk.press(g, "accept")
    assert posted(g) == [16051]


def test_hand_picked_carry_item_is_priced():
    rt, ns, g = boot()
    itf = g.AuctionHouseFrame.ItemSellFrame
    itf.shown = True; itf.item = g.mkLoc(999); itf.listDisplayedItemKey = g.C_AuctionHouse.MakeItemKey(999)
    results(rt, g, 999, 4500)
    pk.press(g, "accept")                                      # the hand-pick wins: priced, nothing loaded
    assert posted(g) == [] and itf.price == 4500


def test_sell_tab_closed_and_posting_moves_on():
    rt, ns, g = boot()
    g.listing = False
    n = len(g.printed)
    pk.press(g, "accept")
    assert posted(g) == [] and "Open the Sell tab, then press Accept" in pk.out_since(g, n)
    assert pk.banner(g)[1].startswith("Open the Sell tab: Accept loads it"), pk.banner(g)
    g.listing = True
    pk.press(g, "accept"); assert posted(g) == [16051]
    # the player posts both: Blizzard empties the frame, the bags change, the queue moves to the next item
    itf = g.AuctionHouseFrame.ItemSellFrame
    itf.item = None; itf.UpdatePostState(itf)
    g.COUNTS[16051] = 0
    g.fire("BAG_UPDATE_DELAYED")
    pk.press(g, "accept")
    assert posted(g) == [16051, 999], posted(g)


def test_slash_and_no_new_player_state():
    rt, ns, g = boot(on=False)
    n = len(g.printed)
    g.SlashCmdList["WUWEI"]("keys sell on")
    assert g.WuweiDB.keysSellSelect is True and "sell queue: on" in pk.out_since(g, n)
    g.SlashCmdList["WUWEI"]("keys sell off")
    assert g.WuweiDB.keysSellSelect is False
    n = len(g.printed); g.SlashCmdList["WUWEI"]("keys sell maybe")
    assert "usage: /wuwei keys sell [on|off]" in pk.out_since(g, n)
    g.SlashCmdList["WUWEI"]("keys sell")
    assert g.WuweiDB.keysSellSelect is False and len(g.bindings) == 0
    # Keys.lua: SetPostItem only in LoadPlay; SetBinding/SaveBindings only in Keys.Slash's "default" branch; never a
    # CVar, a duration, ClearPostItem or a Post call
    src = (p1.ROOT / "Keys.lua").read_text().splitlines()
    code = [(i, l.split("--", 1)[0]) for i, l in enumerate(src, 1)]
    load = next(i for i, l in code if re.match(r"local function LoadPlay\(", l))
    load_end = next(i for i, l in code if i > load and l.startswith("end"))
    for i, l in code:
        if re.search(r"\bSetPostItem\b", l) and "ahf.SetPostItem" in l:
            assert load < i < load_end, (i, l)
        assert not re.search(r"\bSetCVar\b|C_CVar|SetDuration|ClearPostItem|\bPostItem\b|PostCommodity", l), (i, l)
    slash = next(i for i, l in code if l.startswith("function Keys.Slash("))
    default = next(i for i, l in code if i > slash and 'arg == "default"' in l)
    slash_end = next(i for i, l in code if i > slash and l.startswith("end"))
    for i, l in code:
        if re.search(r"\bSetBinding\(|\bSaveBindings\(", l):
            assert default < i < slash_end, (i, l)


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-117 harness: OK")


if __name__ == "__main__":
    main()
