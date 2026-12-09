"""Wuwei SPEC D-120: the post decision block. The verdict in one word (POST / MATCH / HOLD / HOLD-SET), what Accept
does now, the expected value of listing for 2, 8 or 24 hours, and how long a HOLD's cheaper units take to clear.

  uv run --no-project --with lupa python tools/luatest/wuwei_d120_test.py
Pure checks over Post.PSell / Post.EV / Carry.Verdict / Post.DecisionLines, then the live box through the carry mocks
(line 7976: ask 9g88s, min 6g62s95c, buy limit 4g90s; Blackwater = Gadgetzan; mock deposits item 50 x qty x index).
"""
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402

pk = pc.pk
strip = p1.strip_colors
DUR = 'AUCTION_DURATION_ONE = "2 Hours"; AUCTION_DURATION_TWO = "8 Hours"; AUCTION_DURATION_THREE = "24 Hours"'


def boot():
    rt, ns, g = pc.boot()
    rt.execute(DUR)
    return rt, ns, g


def test_psell_and_ev_by_hand():
    rt, ns, g = boot()
    P = ns.Post
    assert abs(P.PSell(1, 0) - (1 - math.exp(-1))) < 1e-9                       # nothing ahead: 1 - e^-lambda
    assert abs(P.PSell(2, 1) - (1 - 3 * math.exp(-2))) < 1e-9                   # one unit ahead: needs two sales
    assert P.PSell(0, 0) == 0 and P.PSell(None, 0) == 0
    o = rt.table_from({"price": 10000, "qty": 1, "rate": 0.15, "cost": 5000, "perDay": 3, "ahead": 0,
                       "deposits": rt.table_from({1: 100, 2: 400, 3: 1200})})
    ev = P.EV(o)
    gain = 8500 - 5000
    for i, h in ((1, 2), (2, 8), (3, 24)):
        p = 1 - math.exp(-3 * h / 24)
        assert abs(ev[i].p - p) < 1e-9 and abs(ev[i].ev - (p * gain - (1 - p) * o.deposits[i])) < 1e-6, (i, ev[i].ev)
    assert ev.best == 3 and ev.src == "rate"
    # no sales rate: the labelled default (p24 0.5, scaled)
    o.perDay = None
    ev = P.EV(o)
    assert ev.src == "default" and abs(ev[3].p - 0.5) < 1e-9 and abs(ev[2].p - (1 - 0.5 ** (1 / 3))) < 1e-9
    # a thin market with a big deposit: the shorter duration wins (ties go to the shorter)
    o.perDay, o.ahead = 0.3, 2
    o.deposits = rt.table_from({1: 100, 2: 400, 3: 3000})
    ev = P.EV(o)
    assert ev.best in (1, 2) and ev[3].ev < ev[ev.best].ev
    assert P.EV(rt.table_from({"price": 0})) is None


def verdict(rt, ns, e, live, basis=None):
    return ns.Carry.Verdict(rt.table_from(e), rt.table_from(live), basis)


def rows(rt, *r):
    return rt.table_from([rt.table_from({"unit": u, "qty": q}) for u, q in r])


def test_hold_kinds_and_set_pieces():
    rt, ns, g = boot()
    base = {"id": 7976, "ask": 98800, "min": 66295, "cut": 0.15, "buyMax": 49000}
    # under the min
    v = verdict(rt, ns, base, {"ready": True, "lowest": 60000, "rows": rows(rt, (60000, 3), (61000, 1), (70000, 2))})
    assert (v.action, v.hold, v.under, v.override, v.overrideWhy) == ("hold", "min", 4, 66295, "your min")
    assert strip(v.text) == "HOLD (under your min 6g 62s 95c): cheapest 6g, 4 units under it", strip(v.text)
    # under the cost (break-even above the min)
    v = verdict(rt, ns, base, {"ready": True, "lowest": 85000, "rows": rows(rt, (85000, 1))}, 80000)
    assert (v.hold, v.override, v.overrideWhy) == ("cost", 94118, "your break-even")
    assert strip(v.text).startswith("HOLD (under your cost: break-even 9g 41s 18c)"), strip(v.text)
    # the pipeline's cost counts as cost when the ledger has none
    v = verdict(rt, ns, dict(base, cost=80000), {"ready": True, "lowest": 85000})
    assert v.hold == "cost"
    # a set piece: break-even alone is the gate (min ignored); under it, HOLD-SET and no override
    sp = dict(base, setPiece=True, min=90000)
    v = verdict(rt, ns, sp, {"ready": True, "lowest": 85000}, 70000)                 # be 82353 <= 85000 < min
    assert (v.action, v.price) == ("match", 85000), v.action
    v = verdict(rt, ns, sp, {"ready": True, "lowest": 80000}, 70000)
    assert (v.action, v.hold, v.override) == ("hold", "set", None)
    assert strip(v.text).startswith("HOLD-SET (under cost: break-even 8g 23s 53c): keep it, a tithe candidate"), strip(v.text)
    # a set piece with no ledger cost falls back to the buy limit as an upper cost
    v = verdict(rt, ns, sp, {"ready": True, "lowest": 50000})
    assert v.hold == "set" and v.gate == math.ceil(49000 / 0.85)
    # POST and MATCH say so first
    assert strip(verdict(rt, ns, base, {"ready": True}).text).startswith("POST · none listed")
    assert strip(verdict(rt, ns, base, {"ready": True, "lowest": 95000}).text).startswith("MATCH · cheaper since the plan")


def test_decision_lines():
    rt, ns, g = boot()
    D = lambda v, **c: [strip(x) for x in ns.Post.DecisionLines(rt.table_from(v), rt.table_from(c)).values()]
    assert D({"action": "match", "price": 95000})[0] == "Accept sets 9g 50s · Skip: next play"
    assert D({"action": "post", "price": 98800}, unit=98800, sellQueue=True)[0] == \
        "Accept: the price is already 9g 88s; click Blizzard's Post · Skip: hold it, load the next"
    assert D({"action": "hold", "hold": "min", "override": 66295, "overrideWhy": "your min", "under": 3})[0] == \
        "Accept twice sets 6g 62s 95c (your min) · Skip: next play"
    assert D({"action": "hold", "hold": "set", "under": 1})[0].startswith("Accept: writes nothing (a set piece under cost")
    assert D({"action": "wait"})[0].startswith("Accept: listings still loading")
    # the wait line: units under the gate and the time to clear them at the house's sales rate
    lines = D({"action": "hold", "hold": "min", "override": 66295, "overrideWhy": "your min", "under": 3}, perDay=3)
    assert lines[-1] == "wait: 3 units under it; ~1d to clear at 3.0/day", lines


def test_live_box_match_hold_and_set_piece():
    rt, ns, g = boot()
    pc.at_blackwater(g)
    rt.execute("local ns = ... ns.PRICES = { houses = { 114, 117 }, items = { [7976] = ';,,,,,10,30' } }", ns)
    rt.execute("ITEMS[7976] = { { 95000, 2 } }")                       # one auction of 2 at 9g 50s each (P-028)
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=0)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    lines = [l for l in pc.box(g).split("\n") if not l.startswith("note:")]   # D-122's note line has its own test
    assert lines[1].startswith("MATCH · cheaper since the plan: cheapest 9g 50s (2 under the ask)"), lines
    assert lines[2] == "Accept sets 9g 50s · Skip: next play", lines
    assert lines[3].startswith("EV 2 Hours +") and "→ 24 Hours (p from 3.0 sold/day here, 0 ahead)" in lines[3], lines[3]
    assert lines[3].endswith("· you have 8 Hours selected"), lines[3]               # the dropdown is on 8 h
    assert not any(l.startswith("Duration:") for l in lines)                          # the EV line replaces D-118's hint
    # HOLD: under the min, with the cost of posting at the min anyway and the time to clear
    rt.execute("ITEMS[7976] = { { 60000, 3 } }")
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    lines = [l for l in pc.box(g).split("\n") if not l.startswith("note:")]   # D-122's note line has its own test
    assert lines[1] == "HOLD (under your min 6g 62s 95c): cheapest 6g, 3 units under it", lines
    assert lines[2] == "Accept twice sets 6g 62s 95c (your min) · Skip: next play", lines
    assert lines[3].startswith("If posted at 6g 62s 95c anyway: EV 2 Hours") and "3 ahead" in lines[3], lines[3]
    assert lines[4] == "wait: 3 units under it; ~1d to clear at 3.0/day", lines
    # a set piece under cost: the first and second press write nothing
    rt.execute("C_Item.GetItemInfo = function(id) if id == 7976 then return 'n', nil, 2, 1, 1, 'a', 'b', 1, 'c', 1, 1, 4, 1, 1, 0, 77 end end")
    ns.Ledger.Add("buy", 7976, 1, 70000, "test", rt.eval("{ total = 70000 }"))
    g.blizzSet(itf, 10000)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    lines = [l for l in pc.box(g).split("\n") if not l.startswith("note:")]   # D-122's note line has its own test
    assert lines[1].startswith("HOLD-SET (under cost: break-even 8g 23s 53c): keep it, a tithe candidate"), lines
    assert lines[2].startswith("Accept: writes nothing"), lines
    n = len(g.filledWith)
    g.AuctionHouseFrame.shown = True
    g.Wuwei_Accept(); g.Wuwei_Accept()
    assert len(g.filledWith) == n and itf.price == 10000


def test_opportunity_line():
    rt, ns, g = boot()
    pc.at_blackwater(g)
    # Horde: sold at 9g on 5 sales; Blackwater: 3 sold per day
    rt.execute("local ns = ... ns.PRICES = { houses = { 114, 117 }, items = { [7976] = ',,,,90000,5,20;,,,,,10,30' } }", ns)
    rt.execute("ITEMS[7976] = { { 95000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=0)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    txt = pc.box(g)
    vendor = ns.Post.Read().vendor or 0
    horde = 90000 * 0.95 - vendor * 0.025 * 24
    want = "elsewhere: Horde ~%s net" % ns.Prices.Money(horde)
    assert want in txt and "(per unit)" in txt, (want, txt)
    lines = txt.split("\n")
    assert lines.index([l for l in lines if l.startswith("elsewhere:")][0]) < lines.index([l for l in lines if l.startswith("Paid")][0])
    # on a HOLD the same line is the carry-back alternative
    rt.execute("ITEMS[7976] = { { 60000 } }")
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "carry back: Horde ~" in pc.box(g), pc.box(g)
    # nothing known elsewhere: no line
    rt.execute("local ns = ... ns.PRICES = nil", ns)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    assert "carry back" not in pc.box(g) and "elsewhere" not in pc.box(g), pc.box(g)


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-120 harness: OK")


if __name__ == "__main__":
    main()
