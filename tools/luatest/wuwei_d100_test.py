"""Wuwei 0.22.0 (SPEC D-100): a price under the carry floor is flagged, and the HOLD line names the box price.

  uv run --no-project --with lupa python tools/luatest/wuwei_d100_test.py
Reuses the carry mocks (line 7976: ask 9g88s, floor 7g90s40c).
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as pc  # noqa: E402


def test_guard_floor_first():
    rt, ns, g = pc.boot()
    G = ns.Post.Guard
    assert G(57000, 57000, 129998, 103999) == "CHECK PRICE: 5g 70s is under your carry floor 10g 39s 99c"
    assert G(57000, 57000, 129998, None) is None              # the 0.21.1 checks alone pass a matched cheap listing
    assert G(110000, 57000, 129998, 103999) is None           # at or over the floor: the market checks only
    assert G(5000000, 57000, 129998, 103999).startswith("CHECK PRICE: 500g is over 3x the cheapest listing")
    assert G(0, 57000, 129998, 103999) is None


def test_hold_with_blizzards_prefill_is_flagged():
    """12-01: another listing far under the floor; Wuwei held, Blizzard's pre-fill of that price stayed and was posted."""
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute("ITEMS[7976] = { { 40000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=40000)  # Blizzard's default: the cheapest listing's price
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey); g.flushTimers()
    txt = pc.box(g)
    assert "HOLD" in txt and " · box 4g" in txt, txt
    # D-122: on HOLD the check is said once, on the verdict line
    assert " · box 4g: CHECK PRICE, under your floor" in txt and "is under your carry floor" not in txt, txt
    assert len(g.filledWith) == 0 and itf.price == 40000              # nothing written without the key
    itf.price = 98800; itf.UpdatePostState(itf)                       # the player types the ask: the warning goes
    txt = pc.box(g)
    assert "CHECK PRICE" not in txt and " · box 9g 88s" in txt, txt


def test_floor_check_before_the_listings_load():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=50000)
    txt = pc.box(g)
    assert "waiting for the listings" in txt and "under your carry floor" in txt, txt


def test_no_floor_check_off_the_carry_list():
    rt, ns, g = pc.boot()
    pc.at_blackwater(g)
    rt.execute("ITEMS[4338] = { { 94100 } }")                  # not a carry line
    itf = pc.sell_item(g, g.AuctionHouseFrame, 4338, price=90000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    txt = pc.box(g)
    assert "CARRY" not in txt and "carry floor" not in txt, txt


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-100 harness: OK")


if __name__ == "__main__":
    main()
