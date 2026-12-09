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
    assert "cut 15% -" in txt and "(assumed)" not in txt, txt             # 15 % at Blackwater is confirmed
    assert "Sell at 9g 50s (Blizzard default)" in txt, txt                # the cheapest listing Blizzard pre-selects


def test_off_the_carry_list_keeps_the_plan_line():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    itf = pc.sell_item(g, g.AuctionHouseFrame, 4338, price=777)
    txt = pc.box(g)
    assert "CARRY" not in txt and "Sell at 7s 77c (typed)" in txt, txt


def test_price_labels():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    g.AuctionHouseFrame.shown = True
    rt.execute("ITEMS[7976] = { { 120000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=10000)        # Blizzard's vendor-based default (mock 10000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "(Blizzard default)" in pc.box(g), pc.box(g)
    g.Wuwei_Accept()                                                       # the plan ask: nobody is cheaper
    assert itf.price == 98800 and "Sell at 9g 88s (set by Wuwei)" in pc.box(g), pc.box(g)
    itf.price = 97000; itf.UpdatePostState(itf)
    assert "Sell at 9g 70s (typed)" in pc.box(g), pc.box(g)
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


def test_note_line_in_the_box_and_the_banner():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute("ITEMS[7976] = { { 95000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=0)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    lines = pc.box(g).split("\n")
    assert lines[1].startswith("MATCH") and lines[2] == "note: wall 18g70s", lines   # under the verdict, where you act
    assert "|cffa0a0a0note: wall 18g70s|r" in g.WuweiPostFrame.text.text
    # the banner at the sell house shows it under the step
    ns.Keys.Rebuild(); ns.Keys.Banner.Refresh()
    while ns.Keys.state.queue[ns.Keys.state.idx].id != 7976:
        pc.pk.press(g, "skip")
    assert pc.pk.banner(g)[1].endswith("\nnote: wall 18g70s"), pc.pk.banner(g)
    # escapes and control characters in the (foreign) note are blanked; an empty note is no line
    e = rt.table_from({"note": "relist|cffff0000 8h\n"})
    assert p_strip(ns.Carry.NoteLine(e)) == "note: relist cffff0000 8h", ns.Carry.NoteLine(e)
    assert ns.Carry.NoteLine(rt.table_from({"note": "  "})) is None and ns.Carry.NoteLine(rt.table_from({})) is None


def test_stale_list_is_not_ignored_silently():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    g.server = g.server + 40 * 3600                                # the list (generated 06:00) is now 41h old ("1d")
    assert ns.Carry.Item(7976) is None and ns.Carry.Stale() is not None
    rt.execute("ITEMS[7976] = { { 95000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=0)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    lines = pc.box(g).split("\n")
    assert lines[0] == "carry list 1d old: ignored (re-export it, or edit a line in /wuwei list) · its ask was 9g 88s", lines
    assert "CARRY plan" not in pc.box(g)
    # an item that isn't on the list, or that sells elsewhere: no line
    itf2 = pc.sell_item(g, g.AuctionHouseFrame, 4338, price=777)
    assert "carry list" not in pc.box(g)
    # the banner says why the carry plays are missing
    ns.Keys.Rebuild(); ns.Keys.Banner.Refresh()
    head, step = pc.pk.banner(g)
    assert "carry list 1d old: ignored" in step, (head, step)
    # switched off by hand: no warning (Carry.Stale is only about age)
    g.WuweiDB.carry = False
    itf.UpdatePostState(itf)
    assert ns.Carry.Stale() is None


def p_strip(s):
    return pc.strip(s)


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-122 harness: OK")


if __name__ == "__main__":
    main()
