"""Wuwei SPEC D-125: equipped items are not stock, and the sell queue never passes an item still in the bags.

  uv run --no-project --with lupa python tools/luatest/wuwei_d125_test.py
Reuses the D-117 sell-queue setup at Blackwater (16051, 999, 7976 in the bags). C_Item.GetItemCount counts equipped
copies too (the owner's report: a bank alt's own equipped Runecloth Reagent Bag was offered for sale), so the mocks put
a copy in an equipped bag slot or a gear slot that GetItemCount sees and the container scan does not.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_d117_test as s  # noqa: E402

pk = s.pk

EQUIP = r"""
EQUIPPED = {}   -- inventory slot -> item id
GetInventoryItemID = function(unit, inv) assert(unit == "player") return EQUIPPED[inv] end
C_Container.ContainerIDToInventoryID = function(bag) return 30 + bag end
"""


def boot():
    rt, ns, g = s.boot()
    rt.execute(EQUIP)
    return rt, ns, g


def reshow(g):
    g.fire("AUCTION_HOUSE_CLOSED"); g.fire("AUCTION_HOUSE_SHOW")


def test_equipped_bag_is_not_stock():
    rt, ns, g = boot()
    rt.execute("BAGS[1][3] = nil")               # 999 is not in any container...
    rt.execute("EQUIPPED[32] = 999")             # ...it is the bag in bag slot 2, and GetItemCount still says 1
    assert g.COUNTS[999] == 1
    assert ns.Inventory.Equipped(999) == 1 and ns.Inventory.BagCount(999) == 0
    reshow(g)
    assert 999 not in s.ids(ns), s.ids(ns)
    assert ns.Stock.Have(999).bags == 0 or ns.Stock.Have(999).bags is None, ns.Stock.Have(999)


def test_equipped_gear_slot_and_a_second_copy_in_the_bags():
    rt, ns, g = boot()
    rt.execute("EQUIPPED[13] = 16051")           # one worn, two counted: one left to sell
    assert ns.Inventory.BagCount(16051) == 1
    reshow(g)
    assert 16051 in s.ids(ns)
    head, _ = pk.banner(g)
    assert "×2" not in head, head


def test_no_inventory_api_changes_nothing():
    rt, ns, g = s.boot()                         # no GetInventoryItemID mock at all
    assert ns.Inventory.Equipped(16051) == 0 and ns.Inventory.BagCount(16051) == 2


def test_nothing_to_post_holds_itself_and_loads_the_next():
    rt, ns, g = boot()
    rt.execute("BAGS[1][2] = nil")               # 16051 counted (an unseen equipped copy) but in no container
    reshow(g)
    assert s.ids(ns)[0] == 16051
    n = len(g.printed)
    pk.press(g, "accept")
    out = pk.out_since(g, n)
    assert "nothing to post in your bags" in out and "held for this visit" in out, out
    assert s.posted(g) == [999] and ns.Keys.Loaded() == 999, s.posted(g)
    assert 16051 not in s.ids(ns)
    reshow(g)                                    # a new visit offers it again (the hold lasts one visit)
    assert s.ids(ns)[0] == 16051


def test_bound_copy_is_never_loaded():
    rt, ns, g = boot()
    rt.execute("""C_Container.GetContainerItemInfo = function(b, sl)
      local id = BAGS[b] and BAGS[b][sl]
      return id and { itemID = id, stackCount = 1, isBound = (id == 16051) } or nil end""")
    n = len(g.printed)
    pk.press(g, "accept")
    assert "nothing to post in your bags" in pk.out_since(g, n)
    assert 16051 not in s.posted(g) and ns.Keys.Loaded() == 999, s.posted(g)


def test_cursor_goes_back_to_the_head_when_the_current_sell_leaves():
    rt, ns, g = boot()
    assert s.ids(ns)[:3] == [16051, 999, 7976], s.ids(ns)
    ns.Keys.state.idx = 2                        # current = 999, with 16051 still in the bags ahead of it
    g.COUNTS[999] = 0                            # 999 posted
    rt.execute("BAGS[1][3] = nil")
    g.fire("BAG_UPDATE_DELAYED")
    q = s.ids(ns)
    assert q[:2] == [16051, 7976], q
    assert ns.Keys.state.queue[ns.Keys.state.idx].id == 16051  # D-080's rule would have left it on 7976


def test_sell_queue_off_keeps_the_positional_rule():
    rt, ns, g = boot()
    g.SlashCmdList["WUWEI"]("keys sell off")
    q = s.ids(ns)
    ns.Keys.state.idx = 2
    gone = q[1]
    g.COUNTS[gone] = 0
    g.fire("BAG_UPDATE_DELAYED")
    assert ns.Keys.state.idx == 2, ns.Keys.state.idx


if __name__ == "__main__":
    fails = 0
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
                print("ok  ", name)
            except Exception as e:  # noqa: BLE001
                fails += 1
                print("FAIL", name, repr(e))
    sys.exit(1 if fails else 0)
