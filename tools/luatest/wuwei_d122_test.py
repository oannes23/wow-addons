"""Wuwei SPEC D-122: one floor in the post box, and labels that say who set what.

  uv run --no-project --with lupa python tools/luatest/wuwei_d122_test.py
Reuses the carry mocks (line 7976: ask 9g88s, min 6g62s95c, floor 7g90s40c; Blackwater = Gadgetzan).
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as pc  # noqa: E402


def test_carry_line_is_the_single_source():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute("ITEMS[7976] = { { 95000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=95000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    txt = pc.box(g)
    lines = txt.split("\n")
    assert lines[0].startswith("CARRY plan: ask 9g 88s"), txt
    assert "not in the plan" not in txt and "plan floor" not in txt, txt
    assert "AH cut 15% -" in txt and "(assumed)" not in txt, txt          # 15 % at Blackwater is confirmed
    assert "price 9g 50s x1 (Blizzard default)" in txt, txt               # the cheapest listing Blizzard pre-selects


def test_off_the_carry_list_keeps_the_plan_line():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    itf = pc.sell_item(g, g.AuctionHouseFrame, 4338, price=777)
    txt = pc.box(g)
    assert "CARRY" not in txt and "price 7s 77c x1 (typed)" in txt, txt


def test_price_labels():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    g.AuctionHouseFrame.shown = True
    rt.execute("ITEMS[7976] = { { 120000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=10000)        # Blizzard's vendor-based default (mock 10000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "(Blizzard default)" in pc.box(g), pc.box(g)
    g.Wuwei_Accept()                                                       # the plan ask: nobody is cheaper
    assert itf.price == 98800 and "price 9g 88s x1 (set by Wuwei)" in pc.box(g), pc.box(g)
    itf.price = 97000; itf.UpdatePostState(itf)
    assert "price 9g 70s x1 (typed)" in pc.box(g), pc.box(g)
    # a second press when the box already holds the verdict price writes nothing and says so
    g.Wuwei_Accept()
    n = len(g.filledWith); before = len(g.printed)
    g.Wuwei_Accept()
    assert len(g.filledWith) == n and "already 9g 88s" in pc.pk.out_since(g, before)


def test_hold_says_it_once():
    """A HOLD with a box price under the floor and a cost basis: one red verdict line, no separate CHECK PRICE line,
    no cost-basis warning (the floor is at or above break-even, so it says the same)."""
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute("local ns = ... ns.Ledger.CostBasis = function() return 60000, 2 end", ns)
    rt.execute("ITEMS[7976] = { { 40000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=40000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    txt = pc.box(g)
    assert txt.count("HOLD") == 1 and " · box 4g: CHECK PRICE, under your floor" in txt, txt
    assert "!" not in txt, txt                                             # no red warning lines left
    # the override is break-even here (6g / 0.85 = 7g 5s 89c, over the min)
    assert "Accept twice sets 7g 5s 89c" in txt, txt


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-122 harness: OK")


if __name__ == "__main__":
    main()
