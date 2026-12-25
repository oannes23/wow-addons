"""Wuwei SPEC D-128: a carry line with hold = 1 is never offered for sale (carry sells, relists, plan sells, reposts,
mail hand-off), also on a stale list; buying is untouched; the post box says HOLD (yours) and Accept writes nothing.

  uv run --no-project --with lupa python tools/luatest/wuwei_d128_test.py
Reuses the D-117 sell-queue and D-123 relist mocks at Blackwater.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as pc  # noqa: E402
import wuwei_d117_test as q  # noqa: E402
import wuwei_d123_test as r  # noqa: E402

pk = pc.pk
LINE = "local ns = ... for _, e in ipairs(ns.CARRY.items) do if e.id == %d then %s end end"


def edit(rt, ns, item, lua):
    rt.execute(LINE % (item, lua), ns)
    ns.Stock.Invalidate()
    ns.Keys.Rebuild()


def test_carry_sell_is_not_offered():
    for flag in ("1", "true"):
        rt, ns, g = q.boot()
        assert 16051 in q.ids(ns)
        edit(rt, ns, 16051, "e.hold = " + flag)
        assert ns.Carry.Held(16051) and ns.Carry.Item(16051).hold
        assert 16051 not in q.ids(ns) and 999 in q.ids(ns), q.ids(ns)
        g.SlashCmdList["WUWEI"]("keys sell off")                       # the plain queue too
        assert 16051 not in q.ids(ns), q.ids(ns)
    rt, ns, g = q.boot()
    for flag in ("0", "false", "'1'", "nil"):                          # anything else is not a hold
        edit(rt, ns, 16051, "e.hold = " + flag)
        assert not ns.Carry.Held(16051) and 16051 in q.ids(ns), flag


def test_no_bag_api_fallback():
    rt, ns, g = q.boot()
    edit(rt, ns, 16051, "e.hold = 1")
    rt.execute("C_Item.GetItemCount = nil")
    ns.Keys.Rebuild()
    assert 16051 not in q.ids(ns) and 999 in q.ids(ns), q.ids(ns)


def test_buying_is_untouched():
    rt, ns, g = q.boot()
    before = [(p.id, p.item.mode) for p in ns.Carry.Plays(114).values()]
    assert (16051, "buy") in before, before
    edit(rt, ns, 16051, "e.hold = 1")
    assert [(p.id, p.item.mode) for p in ns.Carry.Plays(114).values()] == before


def test_relist_blocked_even_when_stale_off_or_without_an_ask():
    add = "local ns = ... ns.CARRY.items[#ns.CARRY.items + 1] = { id = 1234, qty = 0, %s }"
    rt, ns, g = r.boot()
    assert ns.Stock.Return(1234, 117) and 1234 in q.ids(ns)            # the control: no line, so it is offered
    rt.execute(add % "hold = 1", ns)                                   # no ask at all
    ns.Keys.Rebuild()
    assert ns.Carry.Item(1234) is None
    assert ns.Stock.Return(1234, 117) is None and 1234 not in q.ids(ns), q.ids(ns)
    for stale in (True, False):
        for hold in (True, False):
            rt, ns, g = r.boot()
            rt.execute(add % ("ask = 6000" + (", hold = 1" if hold else "")), ns)
            if stale:
                rt.execute("local ns = ... ns.Carry.STALE = -1", ns)
                assert ns.Carry.Stale()
            else:
                g.WuweiDB.carry = False
            assert not ns.Carry.On()
            ns.Stock.Invalidate(); ns.Keys.Rebuild()
            # without the flag an unusable list lets the relist back in; with it, never
            assert (ns.Stock.Return(1234, 117) is None) == hold, (stale, hold)
            assert (1234 not in q.ids(ns)) == hold, (stale, hold, q.ids(ns))


def test_plan_sell_and_repost():
    rt, ns, g = q.boot()
    edit(rt, ns, 16051, "e.hold = 1")
    rt.execute("""local ns = ...
      local real = ns.Plan.Plays
      ns.Plan.Plays = function(h) return { { id = 16051, gain = 1, item = { signal = "SELL", mode = "sell", sellMin = 1 } },
        { id = 999, gain = 1, item = { signal = "SELL", mode = "sell", sellMin = 1 } } } end
      ns.Repost.On = function() return true end
      ns.Repost.Owned = function() return true end
      ns.Repost.All = function() return { { house = 117, item = 16051, auction = 1, ours = 9, suggest = 8 },
        { house = 117, item = 999, auction = 2, ours = 9, suggest = 8 } } end""", ns)
    assert [p.id for p in ns.Repost.Plays(117).values()] == [999]
    ns.Keys.Rebuild()
    assert 16051 not in q.ids(ns) and 999 in q.ids(ns), q.ids(ns)


def test_mail_hand_off():
    rt, ns, g = q.boot()
    rt.execute("""local ns = ...
      ns.House.Detect = function() return 114 end
      NUM_TOTAL_EQUIPPED_BAG_SLOTS = 4
      C_Container.GetContainerNumSlots = function(b) return b == 1 and 4 or 0 end
      C_Container.GetContainerItemID = function(b, s) return BAGS[b] and BAGS[b][s] end""", ns)
    got = [i.id for i in ns.MailHand.Scan().values()]
    assert 16051 in got, got
    edit(rt, ns, 16051, "e.hold = 1")
    assert [i.id for i in ns.MailHand.Scan().values()] == [i for i in got if i != 16051]


def test_post_box_writes_nothing():
    rt, ns, g = q.boot()
    ns.Keys.state.idx = 1
    pk.press(g, "accept")
    assert q.posted(g) == [16051]
    edit(rt, ns, 16051, "e.hold = 1")
    q.results(rt, g, 16051, 90000)
    box = pc.box(g)
    assert "HOLD (yours): this line is marked hold, not for sale" in box, box
    assert "Accept: writes nothing (you marked this line hold)" in box, box
    n, price = len(g.filledWith), g.AuctionHouseFrame.ItemSellFrame.price
    for _ in range(2):                                                 # no second-press override
        ns.Post.KeyPress()
    assert len(g.filledWith) == n and g.AuctionHouseFrame.ItemSellFrame.price == price


def test_shown_and_survives_an_edit():
    rt, ns, g = q.boot()
    assert "held, not for sale" not in ns.Carry.TooltipLine(16051)
    edit(rt, ns, 16051, "e.hold = 1")
    assert "held, not for sale" in ns.Carry.TooltipLine(16051)
    row = [x for x in ns.CarryList.Rows().values() if x.id == 16051][0]
    assert row.hold and any("marked hold" in x for x in ns.CarryList.HaveLines(row).values())
    ns.Carry.Edit(16051, rt.table_from({"ask": 80000}))
    assert ns.Carry.Edited() and ns.Carry.Held(16051)
    ns.Carry.Remove(16051)
    assert not ns.Carry.Held(16051)


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-128 harness: OK")


if __name__ == "__main__":
    main()
