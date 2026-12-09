"""Wuwei SPEC D-123: expiries with no carry line join the sell queue after the carry lines ("relist these"), priced
like a carry line whose floor is break-even: match the cheapest listing if it keeps break-even, else HOLD.

  uv run --no-project --with lupa python tools/luatest/wuwei_d123_test.py
Reuses the D-117 sell-queue mocks at Blackwater (sell queue on). Item 1234 ("Odd Gloves") is not on the carry list:
bought 2 at 30s, listed at 60s at Blackwater, expired two days ago, back in the bags.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402
import wuwei_d117_test as q  # noqa: E402

pk = pc.pk
DAY = 86400

LEDGER = r"""
local now = GetServerTime()
COUNTS[1234] = 2
BAGS[1][4] = 1234
NAMES[1234] = "Odd Gloves"
local l = WuweiDB.ledger
l[#l + 1] = { kind = "buy", itemID = 1234, qty = 2, unit = 3000, total = 6000, ts = now - 6 * 86400, house = 114 }
l[#l + 1] = { kind = "post", itemID = 1234, qty = 1, unit = 6000, ts = now - 5 * 86400, house = 117, auctionID = 41 }
l[#l + 1] = { kind = "expired", itemID = 1234, qty = 1, unit = 6000, ts = now - 2 * 86400, house = 117, auctionID = 41 }
"""


def boot():
    rt, ns, g = q.boot()
    rt.execute(LEDGER)
    ns.Stock.Invalidate()
    ns.Ledger.Invalidate()
    ns.Keys.Rebuild()
    return rt, ns, g


def test_returns_rules():
    rt, ns, g = boot()
    S = ns.Stock
    r = S.Return(1234, 117)
    assert r and (r.unit, r.bags, r.basis) == (6000, 2, 3000), r
    assert S.Return(1234, 114) is None                                  # it expired at Blackwater, not here
    g.server = g.server + 6 * DAY; S.Invalidate()
    assert S.Return(1234, 117) is None                                  # older than 7 days
    g.server = g.server - 6 * DAY
    g.COUNTS[1234] = 0
    assert S.Return(1234, 117) is None                                  # not in the bags
    g.COUNTS[1234] = 2
    rt.execute("local l = WuweiDB.ledger l[#l + 1] = { kind = 'post', itemID = 1234, qty = 1, unit = 5500, ts = GetServerTime(), house = 117 }")
    S.Invalidate()
    assert S.Return(1234, 117) is None                                  # relisted since
    # a carry item is never a relist entry; nor is one with no cost basis
    rt.execute("local l = WuweiDB.ledger l[#l + 1] = { kind = 'expired', itemID = 7976, qty = 1, unit = 98800, ts = GetServerTime(), house = 117 }")
    rt.execute("local l = WuweiDB.ledger l[#l + 1] = { kind = 'buy', itemID = 7976, qty = 1, unit = 40000, ts = 1, house = 114 }")
    rt.execute("local l = WuweiDB.ledger l[#l + 1] = { kind = 'expired', itemID = 999, qty = 1, unit = 5000, ts = GetServerTime(), house = 117 }")
    rt.execute("COUNTS[555] = 1 local l = WuweiDB.ledger l[#l + 1] = { kind = 'expired', itemID = 555, qty = 1, unit = 5000, ts = GetServerTime(), house = 117 }")
    S.Invalidate(); ns.Ledger.Invalidate()
    assert S.Return(7976, 117) is None and S.Return(999, 117) is None
    assert S.Return(555, 117) is None                                   # looted or gifted: no cost basis, no relist entry


def test_queue_after_the_carry_lines():
    rt, ns, g = boot()
    ids = q.ids(ns)
    assert ids[:4] == [16051, 999, 7976, 1234], ids                   # carry sells (likely hold last), then the expiry
    play = ns.Keys.state.queue[4]
    assert play.item.signal == "RELIST" and ns.Keys.Mode(play, 117) == "sell"
    ns.Keys.state.idx = 4
    ns.Keys.Banner.Refresh()
    head, step = pk.banner(g)
    assert head.startswith("[4/") and "RELIST Odd Gloves ×2 in bags · relist (expired 2d ago, last at 60s): match if ≥ break-even" in head, head
    # off: no relist entries (the D-090 queue is unchanged)
    g.SlashCmdList["WUWEI"]("keys sell off")
    assert 1234 not in q.ids(ns)


def test_load_and_price_a_relist():
    rt, ns, g = boot()
    ah = g.AuctionHouseFrame
    ns.Keys.state.idx = 4
    pk.press(g, "accept")                                              # loads it from the bags
    assert q.posted(g) == [1234] and ns.Keys.Loaded() == 1234
    q.results(rt, g, 1234, 7000)                                       # nothing cheaper than its last price: post at it
    box = pc.box(g)
    assert box.startswith("RELIST (expired 2d ago, no carry line): last listed at 60s · floor 35s 30c (your break-even)"), box
    assert "POST · cheapest other 70s: post at the plan ask 60s" in box, box
    pk.press(g, "accept")
    assert ah.ItemSellFrame.price == 6000
    q.results(rt, g, 1234, 5000)                                       # cheaper but above break-even: match
    assert "MATCH · " in pc.box(g)
    pk.press(g, "accept")
    assert ah.ItemSellFrame.price == 5000
    q.results(rt, g, 1234, 3000)                                       # under break-even: HOLD, the override is break-even
    box = pc.box(g)
    assert "HOLD (under your cost: break-even 35s 30c)" in box and "Accept twice sets 35s 30c (your break-even)" in box, box
    n = len(g.filledWith)
    pk.press(g, "accept")
    assert len(g.filledWith) == n
    pk.press(g, "accept")
    assert ah.ItemSellFrame.price == 3530


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-123 harness: OK")


if __name__ == "__main__":
    main()
